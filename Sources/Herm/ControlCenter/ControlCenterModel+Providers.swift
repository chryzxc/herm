import Combine
import Foundation

extension ControlCenterModel {
    func quotaReaderID(for providerID: String) -> String? { providerQuotaReaderIDs[providerID] }

    func providerQuotaDiagnostic(for providerID: String) -> String? {
        providerQuotaDiagnostics["\(HermesRemoteProviderService.readerID).\(providerID)"]
            ?? providerQuotaDiagnostics[providerID]
    }

    static func quotaReaderIDs(isLocalBackend: Bool, only: Set<String>?) -> Set<String> {
        let available = isLocalBackend ? Set(quotaReaders.map(\.id)) : []
        return available.intersection(only ?? available)
    }

    /// Loads the stored Codex account quota through Codex's authenticated usage endpoint,
    /// independently of the active Hermes provider/model. Each provider is
    /// published as soon as its read returns, so one slow service never holds
    /// back the rest. `readerIDs` limits the read to those services and keeps
    /// every other provider's last reading.
    /// `quiet` is the notch's background poll: it skips while another read is
    /// in flight and publishes only real changes, since each publish re-renders
    /// every view observing this model (a scroll hitch every 30s otherwise).
    func refreshProviderQuota(
        only readerIDs: Set<String>? = nil, quiet: Bool = false,
        isLocalBackend override: Bool? = nil
    ) {
        let isLocalBackend = override ?? usesMacSources
        if !isLocalBackend {
            let localIDs = Self.quotaReaderIDs(isLocalBackend: false, only: nil)
            let removed = Set(
                reportedProviderQuotas.filter {
                    let reader = providerQuotaReaderIDs[$0.provider] ?? ""
                    return !localIDs.contains(reader) && reader != HermesRemoteProviderService.readerID
                        && reader != HermesRemoteProviderService.balanceReaderID
                }.map(\.provider))
            reportedProviderQuotas.removeAll { removed.contains($0.provider) }
            providerQuotaReaderIDs = providerQuotaReaderIDs.filter { !removed.contains($0.key) }
            providerQuotaFreshness.checkedAt = providerQuotaFreshness.checkedAt.filter { !removed.contains($0.key) }
            applyProviderQuotaPresentation()
            let pooledKeys = Set(
                reportedProviderQuotas.compactMap { $0.hermesCredential.map(Self.hermesActiveCredentialKey) })
            if !hermesActiveCredentialKeys.isSubset(of: pooledKeys) {
                hermesActiveCredentialKeys.formIntersection(pooledKeys)
            }
        }
        let scheduled = quiet
        let quotaState = projectionRefreshStates["provider.quota"]
        let quiet = quiet && quotaState?.lastSuccess != nil && quotaState?.error == nil && quotaState?.isStale == false
        let generation = UUID()
        let bindingGeneration = clientBindingGeneration
        let clientIdentity = dockModel.map { ObjectIdentifier($0.controlRPCClient) }
        let profile = dockModel?.profileScopeID
        let remoteClient = dockModel?.quickWorkflowClient
        let scope = QuotaPollSchedule.Scope(
            binding: bindingGeneration, client: clientIdentity, profile: profile, local: isLocalBackend)
        let request = QuotaPollSchedule.Request(scope: scope, readers: readerIDs, scheduled: scheduled)
        guard quotaPollSchedule.begin(request, current: providerQuotaGeneration, generation: generation) else { return }
        let deferred = quotaPollSchedule.deferredReaders()
        providerQuotaGeneration = generation
        guard isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration) else {
            quotaPollSchedule.finish(generation)
            providerQuotas = []
            reportedProviderQuotas = []
            providerQuotaFreshness.checkedAt = [:]
            return
        }
        if !quiet { beginProjectionRefresh("provider.quota") }
        // Balance cards derive spend and runway from usage analytics.
        if !quiet, tokenUsage == nil { refreshTokenUsage(days: UsageWorkspaceView.reportDays) }
        let selectedReaderIDs = Self.quotaReaderIDs(isLocalBackend: isLocalBackend, only: readerIDs)
        let readers = Self.quotaReaders.filter { selectedReaderIDs.contains($0.id) && !deferred.contains($0.id) }
        providerQuotaReadsInFlight += 1
        Task { @MainActor in
            defer {
                quotaPollSchedule.finish(generation)
                providerQuotaReadsInFlight -= 1
            }
            var changed = false
            var diagnostics =
                readerIDs == nil
                ? providerQuotaDiagnostics.filter { deferred.contains($0.key) } : providerQuotaDiagnostics
            var seen = Set<String>()
            var errors = Array(diagnostics.filter { deferred.contains($0.key) }.values)
            await withTaskGroup(of: (String, QuotaReadResult).self) { group in
                for reader in readers {
                    group.addTask { await (reader.id, Self.readQuota(reader.read)) }
                }
                for await (readerID, result) in group {
                    guard generation == providerQuotaGeneration, dockModel?.profileScopeID == profile,
                        self.isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration)
                    else { continue }
                    let previous = reportedProviderQuotas.filter { providerQuotaReaderIDs[$0.provider] == readerID }
                    quotaPollSchedule.record(readerID, absent: result.absent && previous.isEmpty)
                    diagnostics[readerID] = nil
                    if let error = result.error {
                        // A failed read keeps the last reading rather than
                        // dropping the provider until the next success.
                        diagnostics[readerID] = error
                        errors.append(error)
                        seen.formUnion(previous.map(\.provider))
                        continue
                    }
                    let snapshots = Self.providerQuotaSnapshots(readerID: readerID, raw: result.value)
                    let snapshotIDs = Set(snapshots.map(\.provider))
                    seen.formUnion(snapshotIDs)
                    var checkedAt = providerQuotaFreshness.checkedAt
                    for snapshot in previous where !snapshotIDs.contains(snapshot.provider) {
                        providerQuotaReaderIDs[snapshot.provider] = nil
                        checkedAt[snapshot.provider] = nil
                    }
                    for snapshot in snapshots {
                        providerQuotaReaderIDs[snapshot.provider] = readerID
                        checkedAt[snapshot.provider] = snapshot.updatedAt
                    }
                    if checkedAt != providerQuotaFreshness.checkedAt { providerQuotaFreshness.checkedAt = checkedAt }
                    if snapshots.count == previous.count,
                        zip(snapshots, previous).allSatisfy({ pair in pair.0.hasSameContent(as: pair.1) })
                    {
                        continue
                    }
                    let replaced = Set(previous.map(\.provider))
                    reportedProviderQuotas =
                        reportedProviderQuotas.filter { !replaced.contains($0.provider) } + snapshots
                    applyProviderQuotaPresentation()
                    changed = true
                }
            }
            var openRouterDisconnected = false
            if !isLocalBackend,
                readerIDs == nil || readerIDs?.contains(HermesRemoteProviderService.readerID) == true
                    || readerIDs?.contains(HermesRemoteProviderService.balanceReaderID) == true,
                let remoteClient
            {
                let readerID = HermesRemoteProviderService.readerID
                let previous = reportedProviderQuotas.filter { providerQuotaReaderIDs[$0.provider] == readerID }
                do {
                    let result = try await HermesRemoteProviderService.readPartial(
                        client: remoteClient, profile: profile)
                    guard generation == providerQuotaGeneration,
                        isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration),
                        dockModel?.profileScopeID == profile
                    else { return }

                    openRouterDisconnected = result.disconnectedSlugs.contains("openrouter")
                    if openRouterDisconnected {
                        forgetQuota {
                            providerQuotaReaderIDs[$0.provider] == HermesRemoteProviderService.balanceReaderID
                        }
                        diagnostics[HermesRemoteProviderService.balanceReaderID] = nil
                    }
                    let retained = previous.filter { snapshot in
                        result.retainIDs.contains(snapshot.provider)
                            || result.unavailableIDs.contains(snapshot.provider)
                            || result.retainPrefixes.contains { snapshot.provider.hasPrefix($0) }
                            || result.missingUsagePrefixes.contains { snapshot.provider.hasPrefix($0) }
                    }
                    let retainedIDs = Set(retained.map(\.provider))
                    let snapshots = result.snapshots.filter { !retainedIDs.contains($0.provider) }
                    // A kept reading still takes the current pool entry, so its actions never go stale.
                    for index in reportedProviderQuotas.indices
                    where retainedIDs.contains(reportedProviderQuotas[index].provider) {
                        let id = reportedProviderQuotas[index].provider
                        reportedProviderQuotas[index].hermesCredential =
                            result.snapshots.first { $0.provider == id }?.hermesCredential
                    }
                    let replaced = Set(previous.map(\.provider)).subtracting(retainedIDs)
                    reportedProviderQuotas.removeAll { replaced.contains($0.provider) }
                    for id in replaced {
                        providerQuotaReaderIDs[id] = nil
                        providerQuotaFreshness.checkedAt[id] = nil
                    }
                    for snapshot in snapshots {
                        providerQuotaReaderIDs[snapshot.provider] = readerID
                        providerQuotaFreshness.checkedAt[snapshot.provider] = snapshot.updatedAt
                    }
                    reportedProviderQuotas += snapshots
                    seen.formUnion(snapshots.map(\.provider))
                    seen.formUnion(retainedIDs)
                    let diagnosticPrefix = "\(readerID)."
                    diagnostics = diagnostics.filter { !$0.key.hasPrefix(diagnosticPrefix) }
                    for provider in result.missingUsageProviders {
                        diagnostics[diagnosticPrefix + provider] = "Backend did not report quota for this provider."
                    }
                    let missingRetained = retained.contains { snapshot in
                        result.unavailableIDs.contains(snapshot.provider)
                            || result.missingUsagePrefixes.contains { snapshot.provider.hasPrefix($0) }
                    }
                    if result.malformed || missingRetained || !result.missingUsageProviders.isEmpty {
                        let message = "Some backend quota data is unavailable; previous readings may be stale."
                        diagnostics[readerID] = message
                        errors.append(message)
                    } else {
                        diagnostics[readerID] = nil
                    }
                    applyProviderQuotaPresentation()
                    changed = true
                } catch {
                    guard generation == providerQuotaGeneration,
                        isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration),
                        dockModel?.profileScopeID == profile
                    else { return }
                    let message = "Backend quota could not be read. Refresh to try again."
                    diagnostics[readerID] = message
                    errors.append(message)
                    seen.formUnion(previous.map(\.provider))
                }
            }
            if !isLocalBackend, !openRouterDisconnected,
                readerIDs == nil || readerIDs?.contains(HermesRemoteProviderService.readerID) == true
                    || readerIDs?.contains(HermesRemoteProviderService.balanceReaderID) == true,
                let remoteClient
            {
                let readerID = HermesRemoteProviderService.balanceReaderID
                let previous = reportedProviderQuotas.filter { providerQuotaReaderIDs[$0.provider] == readerID }
                do {
                    let balance = try await HermesRemoteProviderBalanceService.read(
                        client: remoteClient, profile: profile)
                    guard generation == providerQuotaGeneration,
                        isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration),
                        dockModel?.profileScopeID == profile
                    else { return }
                    let id = HermesRemoteProviderService.balanceSnapshotID(profile: profile)
                    let snapshot = ProviderQuotaSnapshot(
                        provider: id, displayName: balance.displayName, model: nil, updatedAt: balance.updatedAt,
                        windows: balance.windows, safeDetail: balance.safeDetail)
                    let replaced = Set(previous.map(\.provider))
                    reportedProviderQuotas.removeAll { replaced.contains($0.provider) }
                    for id in replaced {
                        providerQuotaReaderIDs[id] = nil
                        providerQuotaFreshness.checkedAt[id] = nil
                    }
                    reportedProviderQuotas.append(snapshot)
                    providerQuotaReaderIDs[id] = readerID
                    providerQuotaFreshness.checkedAt[id] = snapshot.updatedAt
                    seen.insert(id)
                    diagnostics[readerID] = nil
                    applyProviderQuotaPresentation()
                    changed = true
                } catch {
                    guard generation == providerQuotaGeneration,
                        isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration),
                        dockModel?.profileScopeID == profile
                    else { return }
                    let message = "Backend OpenRouter balance is unavailable. Refresh or check the backend."
                    diagnostics[readerID] = message
                    errors.append(message)
                    seen.formUnion(previous.map(\.provider))
                }
            }
            guard generation == providerQuotaGeneration else { return }
            guard self.isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration),
                dockModel?.profileScopeID == profile
            else {
                // Rebound mid-read: clear the spinner or every later poll,
                // which skips while a read is in flight, would stall.
                recordProjectionFailure("provider.quota", error: "Quota read was interrupted.")
                return
            }
            if providerQuotaDiagnostics != diagnostics {
                providerQuotaDiagnostics = diagnostics
                changed = true
            }
            if readerIDs == nil, reportedProviderQuotas.contains(where: { !seen.contains($0.provider) }) {
                reportedProviderQuotas.removeAll { !seen.contains($0.provider) }
                applyProviderQuotaPresentation()
                changed = true
            }
            if !errors.isEmpty {
                recordProjectionFailure("provider.quota", error: errors[0])
            } else if !seen.isEmpty || (!isLocalBackend && readerIDs == nil && remoteClient != nil) {
                refreshHermesActiveCredentials()
                if !quiet || changed { recordProjectionSuccess("provider.quota") }
            } else {
                recordProjectionFailure("provider.quota", error: errors.first ?? "Provider quota data is unavailable.")
            }
        }
    }

    /// Hermes pools (Codex and the rest) report several accounts at once.
    static func providerQuotaSnapshots(readerID: String, raw: [String: Any]?) -> [ProviderQuotaSnapshot] {
        guard let raw else { return [] }
        if let accounts = raw["_accounts"] as? [[String: Any]] {
            return accounts.compactMap(parseProviderQuota)
        }
        return parseProviderQuota(raw).map { [$0] } ?? []
    }

    /// Loads Hermes' provider catalog (configured and not) into
    /// `hermesProviderRows`, shared by Settings and the Quota page.
    func loadHermesProviderRows() async throws {
        guard let client = dockModel?.quickWorkflowClient else { return }
        let profile = dockModel?.profileScopeID
        let binding = clientBindingGeneration
        let identity = dockModel.map { ObjectIdentifier($0.controlRPCClient) }
        var params: [String: Any] = ["include_unconfigured": true]
        if !usesMacSources {
            params["profile"] = HermesRemoteProviderService.profileName(profile)
        } else if let profile {
            params["profile"] = profile
        }
        let result = try await client.request(
            HermesFeatureIDs.ID.modelOptions.rawValue,
            params: params
        )
        guard isCurrentClient(identity, bindingGeneration: binding), dockModel?.profileScopeID == profile else {
            return
        }
        hermesProviderRows = HermesProviderRow.rows(from: result)
    }

    private static let quotaHermesSlugs = ["opencode": "opencode-go", "glm": "zai", "kimi": "kimi-coding"]

    /// The Settings → Providers row that backs a quota entry, if any. Only
    /// Codex and API-key entries are Hermes-backed; Claude CLI and Antigravity
    /// sign in outside Hermes.
    func hermesRow(for descriptor: QuotaProviderDescriptor) -> HermesProviderRow? {
        let hermesBacked: Bool
        if case .apiKey = descriptor.connect {
            hermesBacked = true
        } else {
            hermesBacked = descriptor.id == "codex-hermes"
        }
        guard hermesBacked else { return nil }
        let id = descriptor.id == "codex-hermes" ? "codex" : descriptor.id
        let matches = hermesProviderRows?.filter {
            QuotaWorkspacePresentation.quotaProviderID(for: $0.slug) == id && $0.access != .external
        }
        // Several Hermes slugs share one quota id (opencode-go/-zen, kimi-coding/-cn); take the one the quota reader reads.
        return matches?.first { $0.slug == Self.quotaHermesSlugs[id] } ?? matches?.first
    }

    /// True for a quota card Hermes doesn't own (Claude CLI, Antigravity):
    /// it is only monitored here and has no Settings → Providers row.
    func isQuotaOnly(_ snapshot: ProviderQuotaSnapshot) -> Bool {
        if snapshot.usesExternalCredentials { return true }
        guard hermesProviderRows != nil, snapshot.hermesCredential == nil,
            let descriptor = QuotaProviderCatalog.descriptor(for: snapshot.provider)
        else { return false }
        return hermesRow(for: descriptor) == nil
    }

    /// Quota catalog entries whose Hermes provider is listed in Settings.
    func isRegisteredInSettings(_ descriptor: QuotaProviderDescriptor) -> Bool {
        if !usesMacSources { return hermesRow(for: descriptor) != nil }
        return hermesProviderRows == nil || hermesRow(for: descriptor) != nil
            || (descriptor.id != "codex-hermes" && descriptor.storageKey == nil)
    }

    func hermesDisconnectRow(for snapshot: ProviderQuotaSnapshot) -> HermesProviderRow? {
        // Mac quota readers can use a shared key regardless of the selected Hermes profile.
        guard !usesMacSources, !snapshot.usesExternalCredentials,
            let descriptor = QuotaWorkspacePresentation.descriptor(forProvider: snapshot.provider)
        else { return nil }
        let profile = dockModel?.profileScopeID
        let reader = providerQuotaReaderIDs[snapshot.provider]
        if reader == HermesRemoteProviderService.balanceReaderID {
            guard snapshot.provider == HermesRemoteProviderService.balanceSnapshotID(profile: profile) else {
                return nil
            }
            return hermesProviderRows?.first { $0.slug == "openrouter" && $0.access != .external }
        }
        guard reader == HermesRemoteProviderService.readerID else { return nil }
        return hermesProviderRows?.first {
            $0.access != .external
                && snapshot.provider.hasPrefix(
                    HermesRemoteProviderService.snapshotPrefix(descriptor.id, profile: profile, slug: $0.slug))
        }
    }

    private static func hermesQuotaSlug(for quotaID: String) -> String {
        quotaID == "codex-hermes" ? "openai-codex" : (quotaHermesSlugs[quotaID] ?? quotaID)
    }

    private func forgetQuota(where matches: (ProviderQuotaSnapshot) -> Bool) {
        let ids = Set(reportedProviderQuotas.filter(matches).map(\.provider))
        guard !ids.isEmpty else { return }
        reportedProviderQuotas.removeAll { ids.contains($0.provider) }
        for id in ids {
            providerQuotaReaderIDs[id] = nil
            providerQuotaFreshness.checkedAt[id] = nil
        }
        applyProviderQuotaPresentation()
    }

    func clearDisconnectedProviderQuota(slug: String, profile: String?, keyStore: ProviderKeyStore = .init()) {
        let mapped = QuotaWorkspacePresentation.quotaProviderID(for: slug)
        let quotaID = mapped == "codex" ? "codex-hermes" : mapped
        if usesMacSources {
            let descriptor = quotaID.flatMap(QuotaProviderCatalog.descriptor(for:))
                .flatMap { Self.hermesQuotaSlug(for: $0.id) == slug ? $0 : nil }
            let hasLegacyKey = descriptor?.storageKey.map(keyStore.contains) ?? false
            forgetQuota {
                $0.hermesCredential?.provider == slug
                    || ($0.provider == descriptor?.id && !$0.usesExternalCredentials && !hasLegacyKey)
                    || (slug == "openai-codex" && $0.provider == "codex-hermes-primary")
            }
        } else if let quotaID {
            let prefix = HermesRemoteProviderService.snapshotPrefix(quotaID, profile: profile, slug: slug)
            let balanceID = slug == "openrouter" ? HermesRemoteProviderService.balanceSnapshotID(profile: profile) : nil
            forgetQuota {
                $0.provider.hasPrefix(prefix) || $0.provider == balanceID
            }
        }
    }

    struct ProviderDisconnect {
        let row: HermesProviderRow
        fileprivate let client: ObjectIdentifier
        fileprivate let binding: UInt64
        fileprivate let profile: String?
    }

    func providerDisconnect(for row: HermesProviderRow) -> ProviderDisconnect? {
        guard let dockModel, !dockModel.profileScopeUnavailable else { return nil }
        return ProviderDisconnect(
            row: row, client: ObjectIdentifier(dockModel.quickWorkflowClient),
            binding: clientBindingGeneration, profile: dockModel.profileScopeID)
    }

    func disconnectHermesProvider(_ target: ProviderDisconnect) async throws {
        try await updateHermesProviderKey(nil, row: target.row, confirmedDisconnect: target)
    }

    func saveHermesProviderKey(_ key: String, row: HermesProviderRow) async throws {
        try await updateHermesProviderKey(key, row: row, confirmedDisconnect: nil)
    }

    private func updateHermesProviderKey(
        _ key: String?, row: HermesProviderRow, confirmedDisconnect: ProviderDisconnect?
    ) async throws {
        guard let dockModel else {
            throw NSError(
                domain: "HermesControl", code: 503,
                userInfo: [NSLocalizedDescriptionKey: "The backend is unavailable."])
        }
        let client = dockModel.quickWorkflowClient
        let profile = dockModel.profileScopeID
        let binding = clientBindingGeneration
        let identity = ObjectIdentifier(client)
        func confirmDisconnectScope() throws {
            guard let confirmedDisconnect, let current = self.dockModel, !current.profileScopeUnavailable,
                confirmedDisconnect.client == ObjectIdentifier(current.quickWorkflowClient),
                confirmedDisconnect.binding == clientBindingGeneration,
                confirmedDisconnect.profile == current.profileScopeID
            else {
                throw NSError(
                    domain: "HermesControl", code: 409,
                    userInfo: [NSLocalizedDescriptionKey: "The backend or profile changed. Reopen Disconnect to retry."]
                )
            }
        }
        let scopedProfile = usesMacSources ? profile : HermesRemoteProviderService.profileName(profile)
        if let key {
            var params: [String: Any] = ["slug": row.slug, "api_key": key]
            if let scopedProfile { params["profile"] = scopedProfile }
            _ = try await client.request(HermesFeatureIDs.ID.modelSaveKey.rawValue, params: params)
        } else {
            try confirmDisconnectScope()
            try await HermesProviderDisconnectService.disconnect(
                row.slug, profile: scopedProfile, client: client, beforeDisconnect: confirmDisconnectScope)
        }
        guard isCurrentClient(identity, bindingGeneration: binding), self.dockModel?.profileScopeID == profile else {
            throw NSError(
                domain: "HermesControl", code: 409,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "The backend or profile changed during the action. Check the original profile."
                ])
        }
        var failures: [String] = []
        if let key {
            failures = await shareProviderKeyWithBots(row: row, key: key, client: client)
            guard isCurrentClient(identity, bindingGeneration: binding), self.dockModel?.profileScopeID == profile
            else {
                throw NSError(domain: "HermesControl", code: 409)
            }
        } else {
            providerQuotaGeneration = UUID()
            clearDisconnectedProviderQuota(slug: row.slug, profile: profile)
        }
        try? await loadHermesProviderRows()
        guard isCurrentClient(identity, bindingGeneration: binding), self.dockModel?.profileScopeID == profile else {
            throw NSError(domain: "HermesControl", code: 409)
        }
        refreshProviderQuota()
        if !failures.isEmpty { throw BotKeyShareError(failures: failures) }
    }

    /// Hermes only attaches `key_env` to providers that aren't connected yet, so
    /// a connected one is looked up in the env catalog by its primary variable.
    private func providerKeyEnv(for row: HermesProviderRow, client: HermesRPCClientProtocol) async -> String? {
        if let keyEnv = row.keyEnv, !keyEnv.isEmpty { return keyEnv }
        guard let vars = try? await client.fetchHTTP("/api/env") else { return nil }
        return vars.first { name, info in
            guard let info = info as? [String: Any] else { return false }
            return info["provider"] as? String == row.slug && info["provider_primary"] as? Bool == true
        }?.key
    }

    /// Hermes keeps API keys per profile and can't read one back, so a new key
    /// is written to every bot profile while it is still in hand. Returns one
    /// "<bot>: <reason>" line per profile Hermes refused.
    @discardableResult
    func shareProviderKeyWithBots(row: HermesProviderRow, key: String, client: HermesRPCClientProtocol) async
        -> [String]
    {
        let binding = clientBindingGeneration
        let identity = dockModel.map { ObjectIdentifier($0.controlRPCClient) }
        let profileID = dockModel?.profileScopeID
        guard let keyEnv = await providerKeyEnv(for: row, client: client) else {
            return ["Hermes doesn't say which environment variable \(row.name) uses"]
        }
        guard isCurrentClient(identity, bindingGeneration: binding), dockModel?.profileScopeID == profileID else {
            return ["The backend or profile changed before sharing completed."]
        }
        let profiles: [[String: Any]]
        do {
            let result = try await client.request(HermesFeatureIDs.ID.profilesList.rawValue, params: [:])
            profiles = result["profiles"] as? [[String: Any]] ?? []
        } catch {
            return ["Couldn't list bots: \(HermesDiagnosticsService.safeSummary(error.localizedDescription))"]
        }
        var failures: [String] = []
        for profile in profiles where (profile["is_default"] as? Bool) != true {
            guard isCurrentClient(identity, bindingGeneration: binding), dockModel?.profileScopeID == profileID else {
                return failures + ["The backend or profile changed before sharing completed."]
            }
            guard let name = profile["name"] as? String else { continue }
            do {
                _ = try await client.sendHTTP(
                    "PUT", path: "/api/env",
                    body: ["key": keyEnv, "value": key, "profile": name, "provider_setup": true])
            } catch {
                failures.append("\(name): \(HermesDiagnosticsService.safeSummary(error.localizedDescription))")
            }
        }
        return failures
    }

    private func clearLegacyQuotaKey(_ storageKey: String) throws {
        do { try ProviderKeyStore().save(nil, storageKey: storageKey) } catch {
            throw NSError(
                domain: "HermesControl", code: 500,
                userInfo: [NSLocalizedDescriptionKey: "Herm’s saved quota key could not be removed."])
        }
    }

    func removeLegacyQuotaKey(for descriptor: QuotaProviderDescriptor) throws {
        guard usesMacSources, let storageKey = descriptor.storageKey else { return }
        try clearLegacyQuotaKey(storageKey)
        forgetQuota { $0.provider == descriptor.id && !$0.usesExternalCredentials }
        refreshProviderQuota()
    }

    /// Rebuilds `providerQuotas` from the last reported snapshots, applying
    /// nicknames and the saved display order without re-reading providers.
    func applyProviderQuotaPresentation() {
        // A pooled key with no usage windows duplicates the provider's own
        // balance card (same credential), so only the balance card shows.
        let readerIDs = Set(reportedProviderQuotas.map(\.provider))
        let balance = reportedProviderQuotas.first {
            providerQuotaReaderIDs[$0.provider] == HermesRemoteProviderService.balanceReaderID
        }
        let singletonID = HermesRemoteProviderService.snapshotID(
            "openrouter", profile: dockModel?.profileScopeID, slug: "openrouter", account: nil)
        let singleton = reportedProviderQuotas.first { $0.provider == singletonID }
        let named = reportedProviderQuotas.filter { snapshot in
            if balance != nil && snapshot.provider == singletonID { return false }
            guard let credential = snapshot.hermesCredential, snapshot.windows.isEmpty,
                let id = QuotaWorkspacePresentation.quotaProviderID(for: credential.provider),
                // Claude and Antigravity read other logins, not this pooled key.
                QuotaProviderCatalog.descriptor(for: id)?.storageKey != nil
            else { return true }
            return !readerIDs.contains(id)
        }.map { snapshot in
            ProviderQuotaSnapshot(
                provider: snapshot.provider,
                displayName: providerNicknameStore.nickname(for: snapshot.provider) ?? snapshot.displayName,
                model: snapshot.model,
                updatedAt: snapshot.provider == balance?.provider
                    ? min(snapshot.updatedAt, singleton?.updatedAt ?? snapshot.updatedAt) : snapshot.updatedAt,
                windows: snapshot.windows + (snapshot.provider == balance?.provider ? singleton?.windows ?? [] : [])
                    + Self.balanceUsageWindows(for: snapshot, usage: tokenUsage),
                safeDetail: snapshot.provider == balance?.provider && singleton != nil
                    ? "Credits: \(snapshot.updatedAt.formatted()); key limit: \(singleton!.updatedAt.formatted())."
                    : snapshot.safeDetail,
                hermesCredential: snapshot.hermesCredential,
                usesExternalCredentials: snapshot.usesExternalCredentials
            )
        }
        providerQuotas = QuotaWorkspacePresentation.ordered(named, savedOrder: providerQuotaOrder)
    }

    /// Pay-as-you-go APIs only report a balance, so their cards add spend,
    /// top model, and runway from Hermes' own usage analytics.
    static func balanceUsageWindows(for snapshot: ProviderQuotaSnapshot, usage: TokenUsageReport?)
        -> [ProviderQuotaWindow]
    {
        guard let usage, usage.days > 0, ["deepseek", "kimi", "openrouter"].contains(snapshot.provider) else {
            return []
        }
        let models = usage.models.filter { model in
            (model.providers.isEmpty ? [model.model] : model.providers)
                .contains { QuotaWorkspacePresentation.quotaProviderID(for: $0) == snapshot.provider }
        }
        guard !models.isEmpty else { return [] }
        let cost = models.reduce(0) { $0 + $1.estimatedCost }
        let tokens = models.reduce(0) { $0 + $1.totalTokens }
        let calls = models.reduce(0) { $0 + $1.apiCalls }
        func window(_ id: String, _ label: String, _ value: String, _ detail: String?) -> ProviderQuotaWindow {
            ProviderQuotaWindow(
                id: id, label: label, remainingPercent: nil, remainingDisplay: value, limitDisplay: detail,
                resetsAt: nil, resetsDisplay: nil)
        }
        var windows = [
            window(
                "hermes-spend", "Spent · last \(usage.days)d", "\(UsageWorkspaceView.cost(cost)) est.",
                "\(UsageWorkspaceView.tokens(tokens)) tokens · \(calls) calls")
        ]
        if let top = models.max(by: { $0.totalTokens < $1.totalTokens }) {
            windows.append(
                window(
                    "hermes-top-model", "Top model", top.model,
                    "\(UsageWorkspaceView.tokens(top.totalTokens)) tokens · \(UsageWorkspaceView.cost(top.estimatedCost))"
                ))
        }
        if cost > 0, let balance = snapshot.windows.lazy.compactMap(\.amount).first {
            let days = balance / (cost / Double(usage.days))
            windows.append(
                window(
                    "hermes-runway", "Runway", days < 1 ? "Under a day" : "~\(Int(days.rounded())) days",
                    "at the \(usage.days)-day pace"))
        }
        return windows
    }

    /// Sets a custom display name (nickname) for a provider. Persists across
    /// app launches. An empty or whitespace-only name restores the default.
    func setProviderNickname(_ nickname: String, for providerID: String) {
        providerNicknameStore.setNickname(nickname, for: providerID)
        applyProviderQuotaPresentation()
    }

    /// Gets the custom display name for a provider, or nil if not set.
    func getProviderNickname(for providerID: String) -> String? {
        providerNicknameStore.nickname(for: providerID)
    }

    /// The name the provider itself reports, ignoring any nickname.
    func reportedProviderName(for providerID: String) -> String? {
        reportedProviderQuotas.first(where: { $0.provider == providerID })?.displayName
    }

    /// Removes the custom nickname for a provider (reverts to default).
    func removeProviderNickname(for providerID: String) {
        providerNicknameStore.removeNickname(for: providerID)
        applyProviderQuotaPresentation()
    }

    /// The user's saved order of connected quota providers, keyed by the
    /// reported provider id so individual Hermes accounts (`codex-hermes-<pool entry id>`) can be
    /// ordered independently.
    var providerQuotaOrder: [String] {
        presentationDefaults.stringArray(forKey: Self.providerQuotaOrderKey) ?? []
    }

    /// Moves `providerID` into the position currently held by `targetID` and
    /// persists the resulting order.
    func moveProviderQuota(_ providerID: String, to targetID: String) {
        let current = providerQuotas.map(\.provider)
        let reordered = QuotaWorkspacePresentation.moving(providerID, to: targetID, in: current)
        guard reordered != current else { return }
        saveProviderQuotaOrder(reordered)
    }

    /// Moves a provider one position up (`offset: -1`) or down (`offset: 1`).
    func moveProviderQuota(_ providerID: String, by offset: Int) {
        let current = providerQuotas.map(\.provider)
        guard let index = current.firstIndex(of: providerID) else { return }
        let target = index + offset
        guard current.indices.contains(target) else { return }
        moveProviderQuota(providerID, to: current[target])
    }

    func saveProviderQuotaOrder(_ ids: [String]) {
        // Keep ids of providers that are temporarily disconnected, after the
        // visible ones, so reconnecting does not lose their saved position.
        let retained = providerQuotaOrder.filter { !ids.contains($0) }
        presentationDefaults.set(ids + retained, forKey: Self.providerQuotaOrderKey)
        applyProviderQuotaPresentation()
    }

    static func hermesCredentialRemovalActionID(_ providerID: String) -> String {
        "quota.hermesCredential.remove.\(providerID)"
    }

    /// Re-reads which pooled credential Hermes would pick next (the `←` row of
    /// `hermes auth list`), keyed `provider/id`. Under `round_robin` that is the
    /// account next in line, since Hermes rotates the order after each pick.
    func refreshHermesActiveCredentials() {
        guard let cli, reportedProviderQuotas.contains(where: { $0.hermesCredential != nil }) else { return }
        let bindingGeneration = clientBindingGeneration
        let clientIdentity = dockModel.map { ObjectIdentifier($0.controlRPCClient) }
        let profile = dockModel?.profileScopeID
        let remoteProfile = usesMacSources ? nil : HermesRemoteProviderService.profileName(profile)
        Task {
            await restoreHermesPrimaryCredentials(cli)
            guard let result = try? await cli.authList(profileID: remoteProfile), result.succeeded,
                isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration),
                dockModel?.profileScopeID == profile
            else { return }
            let active = Self.hermesActiveCredentialKeys(fromAuthList: result.stdout)
            if active != hermesActiveCredentialKeys { hermesActiveCredentialKeys = active }
        }
    }

    /// Primary picked through Make primary, `provider -> pool entry id`.
    var hermesPrimaryCredentials: [String: String] {
        get { presentationDefaults.dictionary(forKey: hermesPrimaryCredentialsScope) as? [String: String] ?? [:] }
        set { presentationDefaults.set(newValue, forKey: hermesPrimaryCredentialsScope) }
    }

    /// Each remote gateway and profile has its own pool, so its picks never mix with this Mac's.
    private var hermesPrimaryCredentialsScope: String {
        guard !usesMacSources, let dockModel else { return Self.hermesPrimaryCredentialsKey }
        return Self.hermesPrimaryCredentialsKey(
            gateway: HermIntentEntityID.gatewayKey(for: dockModel.gatewaySettings), profile: dockModel.profileScopeID)
    }

    static func hermesPrimaryCredentialsKey(gateway: String, profile: String?) -> String {
        "\(hermesPrimaryCredentialsKey).\(gateway).\(profile ?? "default")"
    }

    /// Hermes saves a pool with each process's in-memory priorities, so a
    /// gateway or session that loaded the pool before Make primary writes the
    /// old order back on its next flush (token refresh, rotation). Re-apply the
    /// user's pick whenever it has slipped, but only under `fill_first`, where
    /// order is meant to be stable; a pick whose account is gone is forgotten.
    func restoreHermesPrimaryCredentials(_ cli: HermesCLIAdapter) async {
        let pins = hermesPrimaryCredentials
        let scope = hermesPrimaryCredentialsScope
        guard !pins.isEmpty else { return }
        // A remote editor may still hold another gateway's or profile's strategies.
        if usesMacSources {
            if configEditor.state == .idle { await configEditor.load() }
        } else {
            await configEditor.loadIfNeeded()
        }
        guard configEditor.state == .ready, scope == hermesPrimaryCredentialsScope else { return }
        let credentials = reportedProviderQuotas.compactMap(\.hermesCredential)
        let plan = Self.hermesPrimaryRestorePlan(pins: pins, credentials: credentials) {
            self.poolStrategy(for: $0)
        }
        // Remotely an unmatched account looks the same as a removed one, so its pick is kept.
        if usesMacSources, plan.forget.isEmpty == false {
            hermesPrimaryCredentials = pins.filter { !plan.forget.contains($0.key) }
        }
        for credential in plan.restore {
            _ = try? await cli.authPriority(
                provider: credential.provider, credentialID: credential.id, priority: 0, profileID: credential.profile)
        }
    }

    func poolStrategy(for provider: String) -> String? {
        (configEditor.value("credential_pool_strategies") as? [String: Any])?[provider] as? String
    }

    nonisolated static func hermesPrimaryRestorePlan(
        pins: [String: String],
        credentials: [HermesPooledCredential],
        strategy: (String) -> String?
    ) -> (restore: [HermesPooledCredential], forget: Set<String>) {
        var restore: [HermesPooledCredential] = []
        var forget = Set<String>()
        for (provider, id) in pins {
            let pool = credentials.filter { $0.provider == provider }
            // No cards for the provider yet (read failed): keep the pin, decide next refresh.
            guard !pool.isEmpty else { continue }
            guard let pinned = pool.first(where: { $0.id == id }) else {
                forget.insert(provider)
                continue
            }
            let current = strategy(provider) ?? "fill_first"
            if current == "fill_first", pinned.position != 1 { restore.append(pinned) }
        }
        return (restore, forget)
    }

    func isHermesPinnedPrimary(_ credential: HermesPooledCredential) -> Bool {
        hermesPrimaryCredentials[credential.provider] == credential.id
    }

    func isHermesActiveCredential(_ credential: HermesPooledCredential) -> Bool {
        hermesActiveCredentialKeys.contains(Self.hermesActiveCredentialKey(credential))
    }

    nonisolated static func hermesActiveCredentialKey(_ credential: HermesPooledCredential) -> String {
        "\(credential.provider)/\(credential.id)"
    }

    /// Parses `hermes auth list`: `<provider> (N credentials):` headers, then
    /// entry rows carrying `id=<id>` and a trailing `←` on the selected one.
    nonisolated static func hermesActiveCredentialKeys(fromAuthList output: String) -> Set<String> {
        var provider = ""
        var keys = Set<String>()
        for line in output.split(whereSeparator: \.isNewline) {
            if !line.hasPrefix(" "), let header = line.split(separator: " ").first, line.hasSuffix("credentials):") {
                provider = String(header)
            } else if line.contains("←"),
                let id = line.split(separator: " ").first(where: { $0.hasPrefix("id=") })?.dropFirst(3), !id.isEmpty
            {
                keys.insert("\(provider)/\(id)")
            }
        }
        return keys
    }

    static func hermesCredentialPrimaryActionID(_ providerID: String) -> String {
        "quota.hermesCredential.primary.\(providerID)"
    }

    /// Moves a pooled account to the front of Hermes' pool order through
    /// `hermes auth priority <provider> <id> 0`. Under `round_robin` Hermes
    /// rotates the order after each pick, so it only stays first until then.
    func makeHermesPooledCredentialPrimary(for providerID: String) {
        guard let credential = reportedProviderQuotas.first(where: { $0.provider == providerID })?.hermesCredential
        else { return }
        guard let cli else {
            providerQuotaActionErrors[providerID] =
                "Hermes is not connected, so the account order could not be changed."
            return
        }
        let scope = hermesPrimaryCredentialsScope
        let actionID = Self.hermesCredentialPrimaryActionID(providerID)
        guard beginAction(actionID) else { return }
        providerQuotaActionErrors[providerID] = nil
        Task {
            defer { finishAction(actionID) }
            do {
                let result = try await cli.authPriority(
                    provider: credential.provider, credentialID: credential.id, priority: 0,
                    profileID: credential.profile)
                guard result.succeeded else {
                    let message = Self.safeUserDiagnostic(result.stderr)
                    providerQuotaActionErrors[providerID] =
                        message.isEmpty ? "Hermes could not reorder this account." : message
                    return
                }
                if scope == hermesPrimaryCredentialsScope {
                    hermesPrimaryCredentials[credential.provider] = credential.id
                }
                refreshProviderQuota()
            } catch {
                providerQuotaActionErrors[providerID] = HermesDiagnosticsService.safeSummary(
                    Self.safeUserDiagnostic(error.localizedDescription))
            }
        }
    }

    /// Removes a Hermes-pooled account from Hermes itself through
    /// `hermes auth remove`, so Hermes stops rotating through it too. The Dock
    /// only forgets its own nickname and position after Hermes succeeds.
    func removeHermesPooledCredential(for providerID: String) {
        guard let credential = reportedProviderQuotas.first(where: { $0.provider == providerID })?.hermesCredential
        else { return }
        guard let cli else {
            providerQuotaActionErrors[providerID] = "Hermes is not connected, so the account could not be removed."
            return
        }
        let actionID = Self.hermesCredentialRemovalActionID(providerID)
        guard beginAction(actionID) else { return }
        providerQuotaActionErrors[providerID] = nil
        Task {
            defer { finishAction(actionID) }
            do {
                let result = try await cli.authRemove(
                    provider: credential.provider, credentialID: credential.id, profileID: credential.profile)
                guard result.succeeded else {
                    let message = Self.safeUserDiagnostic(result.stderr)
                    providerQuotaActionErrors[providerID] =
                        message.isEmpty ? "Hermes could not remove this account." : message
                    return
                }
                providerNicknameStore.removeNickname(for: providerID)
                presentationDefaults.set(
                    providerQuotaOrder.filter { $0 != providerID }, forKey: Self.providerQuotaOrderKey)
                forgetQuota { $0.provider == providerID }
                refreshProviderQuota()
            } catch {
                providerQuotaActionErrors[providerID] = HermesDiagnosticsService.safeSummary(
                    Self.safeUserDiagnostic(error.localizedDescription))
            }
        }
    }

    /// Saves the user's preferred catalog order (used for providers without a
    /// saved display position).
    func setProviderOrder(_ providerIDs: [String]) {
        QuotaProviderCatalog.saveProviderOrder(providerIDs)
        applyProviderQuotaPresentation()
    }

    /// Gets the current provider display order based on user preferences.
    func getProviderOrder() -> [String] {
        QuotaProviderCatalog.orderedProviderIDs()
    }

    /// Launches the provider's desktop app so the user can sign in; quota is
    /// re-read shortly afterwards, once the app's local service is up.
    func openProviderApplication(named applicationName: String) {
        Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-a", applicationName]
            try? process.run()
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            self.refreshProviderQuota()
        }
    }

    nonisolated static func readQuota(_ read: @Sendable () async throws -> [String: Any]) async -> QuotaReadResult {
        do {
            let value = try await read()
            let absent = value.isEmpty || (value["_accounts"] as? [[String: Any]])?.isEmpty == true
            return QuotaReadResult(absent: absent, value: value, error: nil)
        } catch {
            let absent: Bool
            switch error {
            case ClaudeQuotaError.absent, AntigravityQuotaError.absent: absent = true
            default: absent = false
            }
            return QuotaReadResult(
                absent: absent, value: nil, error: Self.safeUserDiagnostic(error.localizedDescription))
        }
    }
}

struct BotKeyShareError: LocalizedError {
    let failures: [String]
    var errorDescription: String? { "Saved, but not for every bot. " + failures.joined(separator: "; ") }
}
