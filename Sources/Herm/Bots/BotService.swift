import AppKit
import Combine
import Foundation
import SwiftUI

struct BotCreationPartialError: LocalizedError {
    let profileID: String
    var errorDescription: String? { "Created \(profileID), but its role could not be confirmed." }
}

/// Hermes-owned profile integration. This adapter accepts only the structured
/// profile fields documented by Hermes; it never reads ~/.hermes directly.
@MainActor
final class BotService {
    /// Hermes identifies a profile's forever-chat by its exact session title;
    /// `session.resume` resolves (and lazily creates) it by that title when a
    /// roster row carries no canonical session pointer yet.
    nonisolated static let canonicalBotChatTitle = "Bot Chat"

    private let client: HermesRPCClientProtocol
    private(set) var liveSessionReadSucceeded = false
    private var metadataWriters: Set<String> = []
    private var metadataWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    init(client: HermesRPCClientProtocol) { self.client = client }
    var integrationClient: HermesRPCClientProtocol { client }

    /// Stored session id -> live status, for sessions live in the gateway process.
    func liveSessions() async -> [String: BotLiveSessionStatus] {
        liveSessionReadSucceeded = false
        guard
            let rows = try? await client.request(HermesFeatureIDs.ID.sessionActiveList.rawValue, params: [:])[
                "sessions"] as? [[String: Any]]
        else { return [:] }
        liveSessionReadSucceeded = rows.allSatisfy {
            guard let id = $0["session_key"] as? String, !id.isEmpty, let status = $0["status"] as? String else {
                return false
            }
            return ["idle", "working", "waiting"].contains(status)
        }
        return Self.parseLiveSessions(rows)
    }

    /// A session reported twice keeps its strongest status (waiting > working > idle).
    nonisolated static func parseLiveSessions(_ rows: [[String: Any]]) -> [String: BotLiveSessionStatus] {
        func rank(_ status: BotLiveSessionStatus) -> Int {
            switch status {
            case .waiting: 2
            case .working: 1
            case .idle: 0
            }
        }
        return Dictionary(
            rows.compactMap { row in
                (row["session_key"] as? String).map { ($0, BotLiveSessionStatus(wire: row["status"] as? String)) }
            }, uniquingKeysWith: { rank($0) >= rank($1) ? $0 : $1 })
    }

    func list(onRoster: ((BotInventory) -> Void)? = nil) async -> BotInventory {
        // Some runtimes expose Bots as a managed plugin; desktop-only toggles
        // are not included in this gateway contract.
        let pluginResult = try? await client.request(
            HermesFeatureIDs.ID.pluginsManage.rawValue, params: ["action": "list"])
        let pluginRows = pluginResult?["plugins"] as? [[String: Any]]
        let botPlugin = pluginRows?.first { ($0["key"] as? String) == "hermes-bots" }
        if let botPlugin, botPlugin["status"] as? String != "enabled" {
            return BotInventory(
                availability: .unsupported, bots: [], diagnostic: "The Hermes Bots plugin is not enabled.")
        }
        var roster = await rosterList()
        // Current Hermes builds Bot Mode in and lists no `hermes-bots` row;
        // only an unanswered probe leaves the state unknown.
        roster.isPluginEnabled =
            pluginRows != nil
            && (botPlugin == nil || botPlugin?["status"] as? String == "enabled")
        guard roster.availability == .ready else { return roster }
        onRoster?(roster)
        let statuses = await liveSessions()
        guard !statuses.isEmpty else { return roster }
        let live = statuses.mapValues { $0 != .idle }
        return BotInventory(
            availability: roster.availability,
            bots: roster.bots.map { bot in
                var bot = bot
                let mainID = bot.chat?.sessionID
                bot.mainChatBusy = mainID.flatMap { live[$0] }
                let sessionStates = [bot.recentSession?.sessionID, bot.worker?.sessionID].compactMap { $0 }
                    .filter { $0 != mainID }.compactMap { live[$0] }
                bot.sessionsBusy = sessionStates.isEmpty ? nil : sessionStates.contains(true)
                let states = [bot.mainChatBusy].compactMap { $0 } + sessionStates
                bot.liveBusy = states.isEmpty ? nil : states.contains(true)
                return bot
            }, diagnostic: roster.diagnostic, isPluginEnabled: roster.isPluginEnabled, liveSessions: statuses)
    }

    /// Profile-only inventory for pickers that do not need plugin or live-session state.
    func rosterList() async -> BotInventory {
        do {
            let result = try await client.request(HermesFeatureIDs.ID.profilesList.rawValue, params: [:])
            return try Self.parseInventory(result)
        } catch is ParseError {
            return BotInventory(availability: .malformed, bots: [], diagnostic: "Hermes returned malformed Bot data.")
        } catch let error {
            // Hermes answers unregistered RPCs with `unknown method:`; that is
            // an old runtime, not a transport failure.
            if Self.isUnsupportedMethod(error) {
                return BotInventory(
                    availability: .unsupported, bots: [],
                    diagnostic: "This Hermes runtime does not advertise profile support yet.")
            }
            return BotInventory(
                availability: .unavailable, bots: [],
                diagnostic: "Hermes did not return the Bot roster. \(Self.transportDiagnostic(for: error))")
        }
    }

    static func isUnsupportedMethod(_ error: Error) -> Bool {
        let message = error.localizedDescription.lowercased()
        return message.contains("unknown method") || message.contains("method not found")
    }

    /// Transport error text is Dock- or Hermes-generated status prose, never
    /// roster payload data; keep it bounded for presentation.
    private static func transportDiagnostic(for error: Error) -> String {
        let message = error.localizedDescription
        return message.count <= 160 ? message : String(message.prefix(160))
    }

    func describe(profileID: String) async throws -> BotDetails {
        let result = try await client.request(
            HermesFeatureIDs.ID.profilesDescribe.rawValue, params: ["name": profileID])
        return try Self.parseDetailsResult(result)
    }

    func create(name: String, title: String?, description: String?, cloneFrom: String? = nil, skipsSkills: Bool = false)
        async throws -> BotDetails
    {
        var params: [String: Any] = ["name": name]
        if let description, !description.isEmpty { params["description"] = description }
        if let cloneFrom, !cloneFrom.isEmpty { params["clone_from"] = cloneFrom }
        if skipsSkills { params["no_skills"] = true }
        // Hermes `profiles.create` has no `title` parameter; Bot Mode persists
        // roster titles as profile ui_meta through `profiles.configure`.
        let result = try await client.request(HermesFeatureIDs.ID.profilesCreate.rawValue, params: params)
        let details = try Self.parseCreateResult(result)
        if let title, !title.isEmpty {
            do {
                try await setAndConfirmRosterTitle(profileID: details.id, title: title)
            } catch {
                throw BotCreationPartialError(profileID: details.id)
            }
        }
        return title.flatMap { details.withTitle($0) } ?? details
    }

    func delete(profileID: String) async throws {
        let result = try await HermesCLIAdapter(rpc: HermesControlRPC(client: client)).deleteProfile(
            profileID: profileID)
        guard result.succeeded else {
            throw HermesCLIError.failed(
                result.stderr.isEmpty
                    ? "Hermes rejected profile deletion. Refresh the roster before retrying." : result.stderr)
        }
    }

    func configure(profileID: String, fields: [String: Any]) async throws -> BotDetails {
        guard !fields.keys.contains(where: { Self.blockedFieldKeys.contains($0.lowercased()) }) else {
            throw ParseError.invalid
        }
        // Hermes addresses profiles through the `name` parameter.
        var params = fields
        params["name"] = profileID
        _ = try await client.request(HermesFeatureIDs.ID.profilesConfigure.rawValue, params: params)
        return try await describe(profileID: profileID)
    }

    // MARK: Avatars

    /// `profiles.get_asset` answers a data URL; decode it to raw image bytes.
    func avatarImageData(profileID: String) async -> Data? {
        guard
            let result = try? await client.request(
                HermesFeatureIDs.ID.profilesGetAsset.rawValue, params: ["name": profileID, "asset": "avatar"]),
            (result["found"] as? Bool) == true,
            let dataURL = result["data"] as? String
        else { return nil }
        return Self.decodeDataURL(dataURL)
    }

    func setAvatar(profileID: String, dataURL: String) async throws {
        _ = try await client.request(
            HermesFeatureIDs.ID.profilesSetAsset.rawValue,
            params: ["name": profileID, "asset": "avatar", "data": dataURL])
    }

    func clearAvatar(profileID: String) async throws {
        _ = try await client.request(
            HermesFeatureIDs.ID.profilesSetAsset.rawValue,
            params: ["name": profileID, "asset": "avatar", "clear": true])
    }

    func isImageGenerationAvailable() async -> Bool {
        guard
            let result = try? await client.request(HermesFeatureIDs.ID.imageGenerate.rawValue, params: ["probe": true]),
            (result["available"] as? Bool) == true
        else { return false }
        return true
    }

    /// `image.generate` returns `image_data` (a data URL) or a plain `image`
    /// URL/path when the download step failed.
    func generateAvatarImage(prompt: String) async throws -> String {
        let result = try await client.request(
            HermesFeatureIDs.ID.imageGenerate.rawValue, params: ["prompt": prompt, "aspect_ratio": "square"])
        if let dataURL = result["image_data"] as? String, !dataURL.isEmpty { return dataURL }
        if let image = result["image"] as? String, !image.isEmpty,
            let url = URL(string: image), url.scheme == "https"
        {
            return image
        }
        throw NSError(
            domain: "HermesBots", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Hermes could not generate an avatar image."])
    }

    static func decodeDataURL(_ dataURL: String) -> Data? {
        guard let comma = dataURL.firstIndex(of: ","),
            dataURL.hasPrefix("data:"),
            let base64 = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...]))
        else { return nil }
        return base64
    }

    /// MIME type is derived from the image's magic bytes (WebP: "RIFF" + "WEBP" at offset 8).
    static func encodeDataURL(_ data: Data) -> String? {
        let mime: String
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            mime = "image/png"
        } else if data.starts(with: [0xFF, 0xD8, 0xFF]) {
            mime = "image/jpeg"
        } else if data.count >= 12,
            data.starts(with: Array("RIFF".utf8)),
            Data(data[8..<12]) == Data("WEBP".utf8)
        {
            mime = "image/webp"
        } else {
            return nil
        }
        return "data:\(mime);base64,\(data.base64EncodedString())"
    }

    // MARK: Roster metadata, editing, duplication

    /// Hermes replaces the whole `hermes-bots` ui_meta key on write, so the
    /// full desired metadata block must always be sent together.
    private static let faceAccessoryKey = "hermFaceAccessory"
    private static let faceAccessoriesDisabledKey = "hermFaceAccessoriesDisabled"
    private static let displayNameKey = "hermDisplayName"

    func setRosterMeta(
        profileID: String, title: String?, hidden: Bool?, faceAccessory: HermFaceAccessory? = nil,
        displayName: String? = nil
    ) async throws {
        try await updateRosterMeta(profileID: profileID) { meta in
            if let title {
                if title.isEmpty { meta.removeValue(forKey: "title") } else { meta["title"] = title }
            }
            if let hidden { meta["hidden"] = hidden }
            if let faceAccessory {
                meta[Self.faceAccessoryKey] = faceAccessory.rawValue
                meta.removeValue(forKey: Self.faceAccessoriesDisabledKey)
            }
            if let displayName { meta[Self.displayNameKey] = displayName.isEmpty ? nil : displayName }
        }
    }

    func configureGenerationAccessory(profileID: String, enabled: Bool) async throws -> HermFaceAccessory {
        var accessory: HermFaceAccessory = enabled ? .seeded(for: profileID) : .none
        try await updateRosterMeta(profileID: profileID) { meta in
            guard enabled else {
                meta[Self.faceAccessoriesDisabledKey] = true
                return
            }
            meta.removeValue(forKey: Self.faceAccessoriesDisabledKey)
            if let value = meta[Self.faceAccessoryKey] as? String,
                let saved = HermFaceAccessory(rawValue: value)
            {
                accessory = saved
            } else {
                meta[Self.faceAccessoryKey] = accessory.rawValue
            }
        }
        return accessory
    }

    /// Files the bot into a Hermes Agent Desktop section (`nil` = unassigned).
    /// The name rides along so other clients can rebuild a section they never made.
    func setRosterSection(profileID: String, id: String?, name: String?) async throws {
        try await updateRosterMeta(profileID: profileID) { meta in
            if let id, let name {
                meta["sectionId"] = id
                meta["sectionName"] = name
            } else {
                meta.removeValue(forKey: "sectionId")
                meta.removeValue(forKey: "sectionName")
            }
        }
    }

    private func updateRosterMeta(profileID: String, _ mutate: (inout [String: Any]) -> Void) async throws {
        if !metadataWriters.insert(profileID).inserted {
            await withCheckedContinuation { continuation in
                metadataWaiters[profileID, default: []].append(continuation)
            }
        }
        defer {
            if var waiters = metadataWaiters[profileID], !waiters.isEmpty {
                let next = waiters.removeFirst()
                metadataWaiters[profileID] = waiters.isEmpty ? nil : waiters
                next.resume()
            } else {
                metadataWriters.remove(profileID)
            }
        }
        try Task.checkCancellation()
        let roster = try await client.request(HermesFeatureIDs.ID.profilesList.rawValue, params: [:])
        guard let rows = roster["profiles"] as? [[String: Any]],
            let row = rows.first(where: { ($0["name"] as? String) == profileID })
        else { throw ParseError.invalid }
        var meta: [String: Any] = [:]
        if let raw = row["ui_meta"] {
            guard let uiMeta = raw as? [String: Any] else { throw ParseError.invalid }
            if let bots = uiMeta["hermes-bots"] {
                guard let existing = bots as? [String: Any] else { throw ParseError.invalid }
                meta = existing
            }
        }
        mutate(&meta)
        var params: [String: Any] = ["name": profileID, "ui_meta": ["hermes-bots": meta]]
        if let raw = row["ui_meta_revisions"] {
            guard let revisions = raw as? [String: Int], revisions.values.allSatisfy({ $0 >= 0 }) else {
                throw ParseError.invalid
            }
            params["ui_meta_expected_revisions"] = ["hermes-bots": revisions["hermes-bots"] ?? 0]
        }
        let result = try await client.request(
            HermesFeatureIDs.ID.profilesConfigure.rawValue,
            params: params
        )
        if (result["ok"] as? Bool) == false || (result["applied"] as? [String: Any])?["ui_meta"] as? Bool == false {
            throw ParseError.sectionsFailed(["ui_meta"])
        }
    }

    func setAndConfirmRosterTitle(
        profileID: String, title: String, faceAccessory: HermFaceAccessory? = nil, displayName: String? = nil
    ) async throws {
        try await setRosterMeta(
            profileID: profileID, title: title, hidden: nil, faceAccessory: faceAccessory, displayName: displayName)
        let result = try await client.request(HermesFeatureIDs.ID.profilesList.rawValue, params: [:])
        guard let rows = result["profiles"] as? [[String: Any]],
            let row = rows.first(where: { $0["name"] as? String == profileID }),
            let uiMeta = row["ui_meta"] as? [String: Any],
            let botMeta = uiMeta["hermes-bots"] as? [String: Any],
            (botMeta["title"] as? String) == (title.isEmpty ? nil : title),
            faceAccessory == nil || botMeta[Self.faceAccessoryKey] as? String == faceAccessory?.rawValue,
            displayName == nil
                || botMeta[Self.displayNameKey] as? String == displayName.flatMap({ $0.isEmpty ? nil : $0 })
        else { throw ParseError.invalid }
    }

    func profileDetail(profileID: String) async throws -> BotProfileDetail {
        let result = try await client.request(
            HermesFeatureIDs.ID.profilesDescribe.rawValue, params: ["name": profileID])
        return try Self.parseProfileDetail(result)
    }

    /// The profile's effective config (fallback chain, reasoning, context) via
    /// profile-scoped `config.get full`; `nil` when Hermes can't answer.
    /// Prefers the dashboard's `GET /api/config?profile=`, which Hermes reads on a worker thread;
    /// `config.get` runs on the gateway's RPC read loop, so a roster of them queued and timed out.
    func runtimeConfig(profileID: String) async -> BotRuntimeConfig? {
        if let encoded = profileID.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
            let config = try? await client.fetchHTTP("/api/config?profile=" + encoded), !config.isEmpty
        {
            return Self.parseRuntimeConfig(config)
        }
        guard
            let result = try? await client.request(
                HermesFeatureIDs.ID.configGet.rawValue, params: ["key": "full", "profile": profileID]),
            let config = result["config"] as? [String: Any]
        else { return nil }
        return Self.parseRuntimeConfig(config)
    }

    /// Writes the chain as `fallback_providers` through the profile-scoped
    /// `PUT /api/config` deep-merge. The merge can't delete the legacy
    /// `fallback_model`, so it's blanked; Hermes skips entries without a
    /// provider/model, which leaves `fallback_providers` the whole chain.
    func setFallbacks(profileID: String, _ fallbacks: [BotRuntimeConfig.ModelRef]) async throws {
        let entries: [[String: Any]] = fallbacks.map { ref in
            var entry: [String: Any] = ["provider": ref.provider, "model": ref.model]
            if let baseURL = ref.baseURL { entry["base_url"] = baseURL }
            return entry
        }
        _ = try await client.sendHTTP(
            "PUT", path: "/api/config",
            body: [
                "profile": profileID,
                "config": [
                    "fallback_providers": entries,
                    "fallback_model": ["provider": "", "model": "", "base_url": ""],
                ],
            ])
    }

    /// Same profile-scoped deep-merge as `setFallbacks`. The merge can't delete
    /// keys, so "default"/"auto" are written as empty/0, which the parser reads as unset.
    func setRuntimeLimits(profileID: String, reasoning: String?, contextLength: Int?, compression: Int?) async throws {
        var config: [String: Any] = [:]
        if let reasoning { config["agent"] = ["reasoning_effort": reasoning] }
        if let contextLength { config["model"] = ["context_length": contextLength] }
        if let compression { config["compression"] = ["threshold_tokens": compression] }
        _ = try await client.sendHTTP("PUT", path: "/api/config", body: ["profile": profileID, "config": config])
    }

    /// `model` is either a bare name or `{default, provider}`; blank means unset.
    private static func mainModel(_ value: Any?) -> BotRuntimeConfig.ModelRef? {
        let row = value as? [String: Any]
        guard let name = (row?["default"] as? String) ?? (value as? String), !name.isEmpty else { return nil }
        return .init(provider: row?["provider"] as? String ?? "", model: name)
    }

    static func parseRuntimeConfig(_ config: [String: Any]) -> BotRuntimeConfig {
        func refs(_ value: Any?) -> [BotRuntimeConfig.ModelRef] {
            let rows = (value as? [[String: Any]]) ?? (value as? [String: Any]).map { [$0] } ?? []
            return rows.compactMap { row in
                guard let provider = row["provider"] as? String, let model = row["model"] as? String,
                    !provider.isEmpty, !model.isEmpty
                else { return nil }
                let baseURL = (row["base_url"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                return .init(provider: provider, model: model, baseURL: baseURL)
            }
        }
        var fallbacks: [BotRuntimeConfig.ModelRef] = []
        for ref in refs(config["fallback_providers"]) + refs(config["fallback_model"]) where !fallbacks.contains(ref) {
            fallbacks.append(ref)
        }
        let effort = ((config["agent"] as? [String: Any])?["reasoning_effort"] as? String).flatMap {
            $0.isEmpty ? nil : $0
        }
        return BotRuntimeConfig(
            contextLength: ((config["model"] as? [String: Any])?["context_length"] as? Int).flatMap {
                $0 > 0 ? $0 : nil
            },
            reasoningEffort: effort,
            fallbacks: fallbacks,
            compressionThreshold: ((config["compression"] as? [String: Any])?["threshold_tokens"] as? Int).flatMap {
                $0 > 0 ? $0 : nil
            },
            model: mainModel(config["model"])
        )
    }

    /// Applies an edited snapshot. Guarded (expensive) model pins answer
    /// `confirm_required` and write nothing until the caller re-sends with
    /// `confirmExpensiveModel`.
    func applyProfileEdit(
        profileID: String, title: String, description: String, soul: String, provider: String?, model: String?,
        disabledSkills: [String], enabledToolsets: [String]?, enabledMCPServers: [String], confirmExpensiveModel: Bool,
        faceAccessory: HermFaceAccessory? = nil, displayName: String? = nil
    ) async throws -> BotProfileEditOutcome {
        var params: [String: Any] = [
            "name": profileID,
            "description": description,
            "soul": soul,
            "disabled_skills": disabledSkills,
            "enabled_mcp_servers": enabledMCPServers,
        ]
        if let provider, !provider.isEmpty, let model, !model.isEmpty {
            params["provider"] = provider
            params["model"] = model
            if confirmExpensiveModel { params["confirm_expensive_model"] = true }
        }
        if let enabledToolsets { params["enabled_toolsets"] = enabledToolsets }
        let result = try await client.request(HermesFeatureIDs.ID.profilesConfigure.rawValue, params: params)
        if (result["confirm_required"] as? Bool) == true, let message = result["confirm_message"] as? String {
            return .needsConfirmation(message)
        }
        // Sections are independent: Hermes answers `ok: false` with the failed ones in `applied`.
        if (result["ok"] as? Bool) == false {
            let failed = ((result["applied"] as? [String: Bool]) ?? [:]).filter { !$0.value }.keys.sorted()
            throw ParseError.sectionsFailed(failed)
        }
        try await setAndConfirmRosterTitle(
            profileID: profileID, title: title, faceAccessory: faceAccessory, displayName: displayName)
        return .applied
    }

    /// Pins only the model; `profiles.configure` leaves the sections it is not sent untouched.
    func setModel(profileID: String, provider: String, model: String, confirmExpensiveModel: Bool) async throws
        -> BotProfileEditOutcome
    {
        var params: [String: Any] = ["name": profileID, "provider": provider, "model": model]
        if confirmExpensiveModel { params["confirm_expensive_model"] = true }
        let result = try await client.request(HermesFeatureIDs.ID.profilesConfigure.rawValue, params: params)
        if (result["confirm_required"] as? Bool) == true, let message = result["confirm_message"] as? String {
            return .needsConfirmation(message)
        }
        if (result["ok"] as? Bool) == false { throw ParseError.sectionsFailed(["model"]) }
        return .applied
    }

    func duplicate(profileID: String, newName: String, title: String?) async throws {
        _ = try await create(name: newName, title: title, description: nil, cloneFrom: profileID)
    }

    /// Profile-scoped so a bot only offers providers it holds credentials for.
    func modelOptions(profileID: String) async throws -> [(provider: String, models: [String])] {
        let result = try await client.request(
            HermesFeatureIDs.ID.modelOptions.rawValue, params: ["explicit_only": true, "profile": profileID])
        let providers = result["providers"] as? [[String: Any]] ?? []
        return providers.compactMap { provider in
            guard let name = (provider["slug"] as? String) ?? (provider["name"] as? String) else { return nil }
            return (name, provider["models"] as? [String] ?? [])
        }
    }

    // MARK: Routines (namespaced Hermes cron jobs)

    static let routineTagPrefix = "[bot:"

    static func routineJobName(profileID: String, title: String) -> String { "[bot:\(profileID)] \(title)" }

    /// Hermes namespaces Bot routines as `[bot:<name>] <routine>` cron jobs;
    /// jobs without the tag belong to the core scheduler, not Bot Mode.
    func listRoutines() async -> [BotRoutine] {
        guard
            let result = try? await client.request(HermesFeatureIDs.ID.cronManage.rawValue, params: ["action": "list"]),
            let rows = result["jobs"] as? [[String: Any]]
        else { return [] }
        return rows.compactMap(Self.parseRoutine)
    }

    func createRoutine(profileID: String, title: String, schedule: String, prompt: String) async throws {
        guard Self.isSafeSchedule(schedule) else { throw ParseError.invalid }
        _ = try await client.request(
            HermesFeatureIDs.ID.cronManage.rawValue,
            params: [
                "action": "add", "name": Self.routineJobName(profileID: profileID, title: title),
                "schedule": schedule, "prompt": prompt,
            ])
    }

    func removeRoutine(jobName: String) async throws {
        _ = try await client.request(
            HermesFeatureIDs.ID.cronManage.rawValue, params: ["action": "remove", "name": jobName])
    }

    static func parseRoutine(_ row: [String: Any]) -> BotRoutine? {
        guard let jobName = row["name"] as? String,
            jobName.hasPrefix(routineTagPrefix),
            let closing = jobName.firstIndex(of: "]")
        else { return nil }
        let profileID = String(jobName[jobName.index(jobName.startIndex, offsetBy: routineTagPrefix.count)..<closing])
        let displayTitle = jobName[jobName.index(after: closing)...].trimmingCharacters(in: .whitespaces)
        guard safeID(profileID), !displayTitle.isEmpty,
            let schedule = row["schedule"] as? String, !schedule.isEmpty
        else { return nil }
        let prompt = (row["prompt"] as? String) ?? (row["request"] as? String) ?? (row["task"] as? String)
        return BotRoutine(
            id: jobName, profileID: profileID, name: displayTitle, jobName: jobName,
            schedule: schedule, prompt: prompt, enabled: (row["enabled"] as? Bool) ?? true,
            sessionID: row["session_id"] as? String
        )
    }

    /// Reject control characters and oversized schedule strings before they
    /// reach Hermes; the upstream scheduler owns real validation.
    static func isSafeSchedule(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.count <= 256 && trimmed.rangeOfCharacter(from: .controlCharacters) == nil
    }

    /// Parsing extracts only the stable fields the Dock renders and stores;
    /// unknown keys Hermes adds over time are ignored rather than rejecting
    /// the whole roster. Credential, memory, path, instruction, and tool
    /// payloads are never read into Dock state.
    private static func parseInventory(_ result: [String: Any]) throws -> BotInventory {
        guard let rows = result["profiles"] as? [[String: Any]] else { throw ParseError.invalid }
        let bots = try rows.map(parseSummary).sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        return BotInventory(availability: .ready, bots: bots, diagnostic: "")
    }

    private static func parseSummary(_ raw: [String: Any]) throws -> BotSummary {
        let id = (raw["id"] as? String) ?? (raw["name"] as? String)
        guard let id, safeID(id) else { throw ParseError.invalid }
        let botsMeta = rosterMeta(raw)
        let name =
            botsMeta?.displayName ?? (raw["display_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (raw["name"] as? String) ?? id
        guard name.count <= 512 else { throw ParseError.invalid }
        let chat = try parseChat(raw["chat"] ?? raw["canonical_session"], profileID: id)
        let fallbackChat = try parseChat(raw["last_session"], profileID: id)
        let title = try optionalString(raw, key: "title") ?? rosterTitle(raw)
        let description = try optionalString(raw, key: "description")
        let modelValue = raw["model"]
        let model = try modelValue.flatMap { value -> String? in
            if let string = value as? String { return string }
            if let dictionary = value as? [String: Any] { return try optionalString(dictionary, key: "default") }
            throw ParseError.invalid
        }
        let provider =
            (raw["provider"] as? String)
            ?? (raw["model"] as? [String: Any])?["provider"] as? String
        let worker = try parseWorker(raw["worker_session"])
        let isActive: Bool
        if let value = raw["is_active"] {
            guard let value = value as? Bool else { throw ParseError.invalid }
            isActive = value
        } else {
            isActive = worker?.isLive == true
        }
        let preview = chat?.preview ?? fallbackChat?.preview
        let workerLastActive = worker?.lastActive
        let lastActive = [chat?.lastActive, fallbackChat?.lastActive, workerLastActive].compactMap { $0 }.max()
        var summary = BotSummary(
            id: id, name: name, title: title, description: description, model: model, provider: provider,
            isActive: isActive, chat: chat, recentSession: fallbackChat, worker: worker, avatarURL: avatarURL(raw),
            preview: preview,
            lastActive: lastActive, isHidden: botsMeta?.hidden == true,
            hasAvatar: (raw["has_avatar"] as? Bool) == true,
            hasCustomAvatar: botsMeta?.custom == true,
            isDefault: (raw["is_default"] as? Bool) == true
        )
        summary.sectionID = botsMeta?.sectionID
        summary.sectionName = botsMeta?.sectionName
        summary.faceAccessory = botsMeta?.faceAccessory
        summary.faceAccessoriesDisabled = botsMeta?.faceAccessoriesDisabled == true
        summary.displayNameOverride = botsMeta?.displayName
        return summary
    }

    private static func parseWorker(_ value: Any?) throws -> BotWorkerReference? {
        guard let value, !(value is NSNull) else { return nil }
        guard let worker = value as? [String: Any],
            let sessionID = worker["id"] as? String,
            safeID(sessionID)
        else { throw ParseError.invalid }
        let source = try optionalString(worker, key: "source")
        let title = try optionalString(worker, key: "title")
        return BotWorkerReference(
            sessionID: sessionID,
            source: source,
            title: title,
            lastActive: parseTimestamp(worker["last_active"])
        )
    }

    private struct RosterMeta {
        var title: String?
        var hidden: Bool?
        var custom: Bool?
        var sectionID: String?
        var sectionName: String?
        var faceAccessory: HermFaceAccessory?
        var faceAccessoriesDisabled: Bool
        var displayName: String?
    }

    /// Bot Mode keeps its roster display metadata (title, hidden) in the
    /// profile's `ui_meta['hermes-bots']` block so every client sees it.
    private static func rosterMeta(_ raw: [String: Any]) -> RosterMeta? {
        guard let uiMeta = raw["ui_meta"] as? [String: Any],
            let bots = uiMeta["hermes-bots"] as? [String: Any]
        else { return nil }
        let title = (bots["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let hidden = (bots["hidden"] as? Bool)
        let custom = (bots["custom"] as? Bool) ?? false
        let sectionID = (bots["sectionId"] as? String).flatMap { $0.isEmpty || $0.count > 128 ? nil : $0 }
        let sectionName = (bots["sectionName"] as? String)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty || $0.count > 512 ? nil : $0 }
        return RosterMeta(
            title: (title?.count ?? 0) <= 512 ? title : nil, hidden: hidden, custom: custom,
            sectionID: sectionID, sectionName: sectionName,
            faceAccessory: (bots[faceAccessoryKey] as? String).flatMap(HermFaceAccessory.init(rawValue:)),
            faceAccessoriesDisabled: bots[faceAccessoriesDisabledKey] as? Bool == true,
            displayName: (bots[displayNameKey] as? String).flatMap { $0.isEmpty || $0.count > 512 ? nil : $0 })
    }

    private static func rosterTitle(_ raw: [String: Any]) -> String? { rosterMeta(raw)?.title }

    /// Hermes reports roster avatars as HTTPS URLs or data URLs; a malformed
    /// value degrades to no avatar instead of failing the roster.
    private static func avatarURL(_ raw: [String: Any]) -> URL? {
        guard let string = raw["avatar_url"] as? String, let url = URL(string: string) else { return nil }
        return url.scheme == "https" || url.scheme == "data" ? url : nil
    }

    /// Hermes `profiles.describe` answers a configuration snapshot
    /// (`soul`, skills, toolsets, MCP servers) rather than a roster row.
    /// Only stable identity and the model label enter Dock state.
    private static func parseDetailsResult(_ raw: [String: Any]) throws -> BotDetails {
        guard let name = raw["name"] as? String, safeID(name) else { throw ParseError.invalid }
        let description = try optionalString(raw, key: "description")
        var model: String?
        if let value = raw["model"] {
            if let string = value as? String {
                model = string
            } else if let dict = value as? [String: Any], let defaultModel = dict["default"] as? String {
                model = defaultModel
            } else {
                throw ParseError.invalid
            }
        }
        return BotDetails(id: name, name: name, title: nil, description: description, model: model, chat: nil)
    }

    private static func parseProfileDetail(_ raw: [String: Any]) throws -> BotProfileDetail {
        guard let name = raw["name"] as? String, safeID(name) else { throw ParseError.invalid }
        let modelDict = raw["model"] as? [String: Any]
        let skills = (raw["skills"] as? [[String: Any]] ?? []).compactMap { row -> BotToggleItem? in
            guard let skillName = row["name"] as? String, safeID(skillName) else { return nil }
            return BotToggleItem(id: skillName, label: skillName, enabled: (row["enabled"] as? Bool) ?? true)
        }
        let toolsets = (raw["toolsets"] as? [[String: Any]] ?? []).compactMap { row -> BotToolsetItem? in
            guard let setName = row["name"] as? String, safeID(setName) else { return nil }
            return BotToolsetItem(
                id: setName,
                label: (row["label"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? setName,
                detail: (row["description"] as? String) ?? "",
                toolCount: (row["tool_count"] as? Int) ?? 0,
                enabled: (row["enabled"] as? Bool) ?? false
            )
        }
        let mcpServers = (raw["mcp_servers"] as? [[String: Any]] ?? []).compactMap { row -> BotToggleItem? in
            guard let serverName = row["name"] as? String, safeID(serverName) else { return nil }
            return BotToggleItem(id: serverName, label: serverName, enabled: (row["enabled"] as? Bool) ?? true)
        }
        return BotProfileDetail(
            id: name,
            title: "",
            description: (raw["description"] as? String) ?? "",
            soul: raw["soul"] as? String ?? "",
            provider: modelDict?["provider"] as? String,
            model: modelDict?["default"] as? String,
            skills: skills,
            toolsets: toolsets,
            toolsetsPinned: (raw["toolsets_pinned"] as? Bool) ?? false,
            mcpServers: mcpServers
        )
    }

    /// Hermes `profiles.create` answers `{ok, name, path, mirrored…}`; the
    /// path is deliberately not carried into Dock state.
    private static func parseCreateResult(_ raw: [String: Any]) throws -> BotDetails {
        if let ok = raw["ok"] as? Bool, !ok { throw ParseError.invalid }
        guard let name = raw["name"] as? String, safeID(name) else { throw ParseError.invalid }
        let description = try optionalString(raw, key: "description")
        return BotDetails(id: name, name: name, title: nil, description: description, model: nil, chat: nil)
    }

    private static func parseChat(_ value: Any?, profileID: String) throws -> BotChatReference? {
        guard let value, !(value is NSNull) else { return nil }
        guard let chat = value as? [String: Any],
            let sessionID = (chat["resolved_id"] as? String) ?? (chat["session_id"] as? String)
                ?? (chat["id"] as? String),
            safeID(sessionID)
        else { throw ParseError.invalid }
        return BotChatReference(
            sessionID: sessionID, profileID: profileID, title: try? optionalString(chat, key: "title"),
            preview: try? optionalString(chat, key: "preview"),
            lastActive: parseTimestamp(chat["last_active"] ?? chat["started_at"]))
    }

    private static func parseTimestamp(_ value: Any?) -> Date? {
        if let seconds = value as? Double, seconds > 0 { return Date(timeIntervalSince1970: seconds) }
        if let string = value as? String { return ISO8601Parsing.date(string) }
        return nil
    }

    private static func optionalString(_ raw: [String: Any], key: String) throws -> String? {
        guard let value = raw[key] else { return nil }
        guard let string = value as? String, string.count <= 512 else { throw ParseError.invalid }
        return string
    }
    private static func safeID(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 128 && value.allSatisfy { $0.isLetter || $0.isNumber || ".:_-".contains($0) }
    }
    private static let blockedFieldKeys: Set<String> = ["credentials", "memory", "path", "cwd", "token", "secret"]
    private enum ParseError: LocalizedError {
        case invalid
        case sectionsFailed([String])
        var errorDescription: String? {
            switch self {
            case .invalid: "Hermes returned data Herm cannot read."
            case .sectionsFailed(let names):
                "Hermes did not save: \(names.isEmpty ? "unknown section" : names.joined(separator: ", "))."
            }
        }
    }
}

extension BotDetails {
    fileprivate func withTitle(_ title: String) -> BotDetails {
        BotDetails(id: id, name: name, title: title, description: description, model: model, chat: chat)
    }
}

@MainActor
final class BotModeModel: ObservableObject {
    var integrationClient: HermesRPCClientProtocol? { service?.integrationClient }
    @Published private(set) var inventory = BotInventory(
        availability: .unavailable, bots: [], diagnostic: "Bot inventory is unavailable.")
    {
        didSet {
            rebuildRosterIndex()
            resolveActivity()
            canonicalChatActivity.setChats(inventory.bots.compactMap(\.chat))
        }
    }
    /// O(1) roster lookup for per-row transcript rendering; rebuilt whenever
    /// the inventory is replaced.
    private(set) var botsByID: [String: BotSummary] = [:]
    /// Bumped on every roster or avatar change so transcript rows can compare
    /// bot attribution with an O(1) integer instead of dictionary contents.
    private(set) var rosterRevision = 0
    /// Who is working, blocked or done: the one source the Bot picker and
    /// the notch read. Republishes only when a Bot's status changes.
    let activityPresentation = BotActivityPresentation()
    let canonicalChatActivity = CanonicalBotChatActivity()
    var activity: BotActivityBoard { activityPresentation.board }
    private var activityProjection = BotActivityBoard.Projection()
    let railActivityChanges = PassthroughSubject<Void, Never>()
    private(set) var railActivitySignals = BotActivitySignals()
    var railLiveSessions: [String: BotLiveSessionStatus] { activityProjection.live }
    private var polledSessionStatuses: [String: BotLiveSessionStatus] = [:]
    @Published private(set) var isRefreshing = false
    private var isPolling = false
    var inputIdle: @MainActor () async -> Void = { _ = await DockScrollActivity.waitForInputIdle() }
    private var inventoryWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    var routineInventoryInterval: () -> TimeInterval = { 0 }
    private var lastInventoryAttempt: Date?

    func invalidateInventoryInterval() { lastInventoryAttempt = nil }
    private var isResolvingProfile = false
    private var profileReadyActions: [(String?) -> Void] = []
    @Published private(set) var isCreatingBot = false
    @Published var searchText = ""
    @Published var botCreationError: String?
    @Published private(set) var partialCreatedBotID: String?
    @Published private(set) var creationAdmissionUnconfirmed = false
    @Published private(set) var supportsBotDeletion = false
    @Published private(set) var deletingBotID: String?
    @Published var botDeletionError: String?
    @Published private(set) var selectedProfileID: String?
    @Published private(set) var avatarImages: [String: Data] = [:] {
        didSet {
            rosterRevision &+= 1
            publishMentions()
        }
    }
    /// Bots whose avatar Hermes did not serve; they draw their face instead of waiting.
    @Published private(set) var unavailableAvatarIDs: Set<String> = []
    private var service: BotService?
    let groupChats = GroupChatStore()
    let defaults: UserDefaults
    lazy var folders = BotFolderStore(defaults: defaults)
    private let publishesGlobalMentions: Bool
    private var capabilityAvailable = false
    private let selectedProfileKey = "hermes.dock.selected-profile.v1"

    init(defaults: UserDefaults = .standard, publishesGlobalMentions: Bool = true) {
        self.defaults = defaults
        self.publishesGlobalMentions = publishesGlobalMentions
        seenAt = (defaults.dictionary(forKey: Self.seenKey) as? [String: Double] ?? [:])
            .mapValues { Date(timeIntervalSince1970: $0) }
        if let stored = defaults.string(forKey: selectedProfileKey) {
            let normalized = stored.trimmingCharacters(in: .whitespacesAndNewlines)
            selectedProfileID = normalized.isEmpty ? nil : normalized
        } else {
            selectedProfileID = nil
        }
    }

    private static let seenKey = "hermes.dock.bot-seen.v1"
    /// When the user last looked at each Bot. A Bot is unread when its roster
    /// activity is newer. ponytail: roster `last_active` only; per-session
    /// unread state exists for the selected Bot alone.
    private var seenAt: [String: Date]

    /// Roster refreshes touch this constantly; only persist when asked.
    private func markSeen(_ ids: [String], persist: Bool = true) {
        let now = Date()
        for id in ids { seenAt[id] = now }
        if persist { defaults.set(seenAt.mapValues(\.timeIntervalSince1970), forKey: Self.seenKey) }
    }

    func hasUnread(_ bot: BotSummary) -> Bool {
        // Chats tracks sessions only; main-chat replies belong to the Bots page.
        guard bot.id != selectedProfileID, let last = bot.sessionsLastActive, let seen = seenAt[bot.id] else {
            return false
        }
        return last > seen
    }

    private func rebuildRosterIndex() {
        // First sighting is the baseline, so existing history is not "unread".
        let fresh = inventory.bots.filter { seenAt[$0.id] == nil }.map(\.id)
        if !fresh.isEmpty { markSeen(fresh) }
        if let selectedProfileID { markSeen([selectedProfileID], persist: false) }
        botsByID = Dictionary(inventory.bots.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        rosterRevision &+= 1
        publishMentions()
    }

    private func publishMentions() {
        if publishesGlobalMentions { BotMentions.update(bots: inventory.bots, avatars: avatarImages) }
    }

    var bots: [BotSummary] { inventory.bots }

    private var bannerTask: Task<Void, Never>?
    private var bannerPrompts: [ProfileScopedID: SidebarSessionStatus] = [:]
    private var bannerAttention: [String: SidebarSessionStatus] = [:]

    private func announce(_ events: [BotActivityEvent]) {
        let updatedBots = Set(events.map(\.botID))
        let combined = events + activityPresentation.banner.filter { !updatedBots.contains($0.botID) }
        activityPresentation.banner =
            combined.filter { $0.status.requiresInput } + combined.filter { !$0.status.requiresInput }
        bannerTask?.cancel()
        bannerTask = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { activityPresentation.banner = [] }
        }
    }

    var filteredBots: [BotSummary] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return inventory.bots }
        return inventory.bots.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || ($0.title?.localizedCaseInsensitiveContains(query) ?? false)
                || ($0.description?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    /// Welcome and voice share the same identity and confirmed plugin gate.
    func orbHermFaceID(profileID: String?) -> String? {
        guard inventory.availability == .ready, inventory.isPluginEnabled,
            let bot = (profileID ?? selectedProfileID).flatMap({ botsByID[$0] })
                ?? visibleBots.first(where: \.isDefault),
            BotAvatarView.showsHermFace(avatarImages[bot.id], id: bot.id)
        else { return nil }
        return bot.id
    }

    /// The bot a voice conversation is with: the session's bot, else the default one.
    /// Unlike the orb face it doesn't need the bot plugin, and it covers uploaded avatars.
    func voiceBot(profileID: String?) -> BotSummary? {
        guard inventory.availability == .ready else { return nil }
        return (profileID ?? selectedProfileID).flatMap { botsByID[$0] }
            ?? inventory.bots.first { $0.isDefault && !$0.isHidden }
    }

    /// A voice request can start the shared poll or join one already running.
    /// Both callers wait only for the roster, with their own deadline.
    func readyRoster(timeout: Duration = .seconds(3)) async -> [BotSummary] {
        let deadline = ContinuousClock.now + timeout
        if inventory.availability != .ready, !Task.isCancelled, timeout > .zero,
            let service = beginInventoryRead(force: false, probeCapability: true, minimumInterval: 0, now: .now)
        {
            Task { await readInventory(from: service) }
        }
        while inventory.availability != .ready, isRefreshing || isPolling, !Task.isCancelled,
            ContinuousClock.now < deadline
        {
            await waitForInventoryRead(until: deadline)
        }
        return inventory.availability == .ready ? inventory.bots.filter { !$0.isHidden } : []
    }

    /// Join the current read without waking the main actor every 20–50 ms. Each waiter owns its
    /// deadline and cancellation, so a timed-out voice request never cancels the shared poll.
    private func waitForInventoryRead(until deadline: ContinuousClock.Instant? = nil, cancellable: Bool = true) async {
        let id = UUID()
        let timeout = deadline.map { deadline in
            Task { [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                self?.inventoryWaiters.removeValue(forKey: id)?.resume()
            }
        }
        defer { timeout?.cancel() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { inventoryWaiters[id] = $0 }
        } onCancel: {
            guard cancellable else { return }
            Task { @MainActor [weak self] in self?.inventoryWaiters.removeValue(forKey: id)?.resume() }
        }
    }

    private func finishInventoryRead() {
        finishProfileResolution()
        if isRefreshing { isRefreshing = false } else { isPolling = false }
        let waiting = inventoryWaiters
        inventoryWaiters.removeAll()
        for waiter in waiting.values { waiter.resume() }
    }

    var canCreateBots: Bool { capabilityAvailable && inventory.availability == .ready }

    func bind(to client: HermesRPCClientProtocol, capabilityAvailable: Bool) {
        canonicalChatActivity.reset()
        lastInventoryAttempt = nil
        supportsBotDeletion = false
        partialCreatedBotID = nil
        service = BotService(client: client)
        self.capabilityAvailable = capabilityAvailable
        groupChats.bind(to: client)
    }

    /// A starved or stale capability snapshot must not tear down a roster
    /// Hermes just served successfully.
    func setCapabilityAvailable(_ available: Bool) {
        capabilityAvailable = available
        if !available, inventory.availability != .ready {
            inventory = BotInventory(
                availability: .unsupported, bots: [],
                diagnostic: "Bot Mode requires a Hermes runtime with profile support.")
        }
    }

    func refresh() {
        Task { @MainActor in await refreshNow() }
    }

    /// Hermes' own Bot Mode feature-detects by calling `profiles.list`
    /// directly instead of trusting a capability batch: the RPC answer is the
    /// capability. `force` follows that model so a user-opened page verifies
    /// the contract even when the batch probe starved.
    func refreshNow(
        force: Bool = false, probeCapability: Bool = false, minimumInterval: TimeInterval = 0, now: Date = Date(),
        routine: Bool = true, onProfileReady: ((String?) -> Void)? = nil
    ) async {
        if let onProfileReady {
            if isResolvingProfile {
                profileReadyActions.append(onProfileReady)
            } else if isRefreshing || isPolling || service == nil {
                onProfileReady(selectedProfileID)
            }
        }
        guard
            let service = beginInventoryRead(
                force: force, probeCapability: probeCapability,
                minimumInterval: routine && minimumInterval > 0
                    ? max(minimumInterval, routineInventoryInterval()) : minimumInterval,
                now: now)
        else { return }
        if let onProfileReady { profileReadyActions.append(onProfileReady) }
        await readInventory(from: service)
    }

    // Reserve the read on the main actor before scheduling any asynchronous work.
    private func beginInventoryRead(
        force: Bool, probeCapability: Bool, minimumInterval: TimeInterval, now: Date
    ) -> BotService? {
        guard let service, !isRefreshing, !isPolling else { return nil }
        // `.unavailable` is a transport failure, so polling keeps retrying it.
        let canProbe = force || probeCapability || capabilityAvailable
        let canRetry = inventory.availability == .ready || inventory.availability == .unavailable
        guard canProbe || canRetry else { return nil }
        if !force, let lastInventoryAttempt, now.timeIntervalSince(lastInventoryAttempt) < minimumInterval {
            return nil
        }
        lastInventoryAttempt = now
        // Background polls stay unpublished so the sidebar rail does not
        // rebuild twice every 10s; only explicit refreshes show a spinner.
        if force { isRefreshing = true } else { isPolling = true }
        isResolvingProfile = true
        return service
    }

    private func readInventory(from service: BotService) async {
        guard self.service === service else {
            finishInventoryRead()
            return
        }
        let activityGeneration = canonicalChatActivity.generation
        var activityRevision = canonicalChatActivity.revision
        var refreshed = await service.list { [self] roster in
            guard canonicalChatActivity.generation == activityGeneration else { return }
            canonicalChatActivity.setChats(roster.bots.compactMap(\.chat))
            activityRevision = canonicalChatActivity.revision
            resolveSelectedProfile(in: roster)
            finishProfileResolution()
        }
        // A changed roster redraws the whole workspace, so a background poll waits out a scroll.
        if isPolling, inventory.availability == .ready { await inputIdle() }
        guard self.service === service, canonicalChatActivity.generation == activityGeneration else {
            finishInventoryRead()
            return
        }
        // A timeout while Hermes is busy or a dropped socket must not wipe a
        // roster Hermes already served: the selector, avatars and working
        // Bots would vanish until restart. Keep it; the next poll retries.
        if refreshed.availability == .unavailable, inventory.availability == .ready {
            canonicalChatActivity.applyPoll([:], succeeded: false, startedAt: activityRevision)
            if inventory.isPluginEnabled != refreshed.isPluginEnabled {
                var retained = inventory
                retained.isPluginEnabled = refreshed.isPluginEnabled
                inventory = retained
            }
            finishInventoryRead()
            return
        }
        capabilityAvailable = refreshed.availability == .ready
        if refreshed.availability != .ready {
            avatarImages = [:]
            routines = []
            isImageGenerationAvailable = false
            activityPresentation.banner = []
            bannerTask?.cancel()
        } else {
            let avatarIDs = Set(refreshed.bots.filter(\.hasAvatar).map(\.id))
            let retained = avatarImages.filter { avatarIDs.contains($0.key) }
            if retained != avatarImages { avatarImages = retained }
        }
        // The gateway's active-session map is an input to the status board,
        // not part of the roster that the workspace and chat rows observe.
        polledSessionStatuses = refreshed.liveSessions
        refreshed.liveSessions = [:]
        if inventory != refreshed {
            let events = BotActivityEvent.events(from: inventory.bots, to: refreshed.bots, excluding: selectedProfileID)
            inventory = refreshed
            if !events.isEmpty {
                NotificationCenter.default.post(name: .hermBotActivity, object: nil, userInfo: ["events": events])
                let visibleEvents = events.filter { bannerAttention[$0.botID] == nil }
                if !visibleEvents.isEmpty { announce(visibleEvents) }
            }
        } else {
            // A status-only poll or an aged-out heartbeat still changes the board.
            resolveActivity()
        }
        canonicalChatActivity.applyPoll(
            polledSessionStatuses, succeeded: service.liveSessionReadSucceeded, startedAt: activityRevision)
        finishInventoryRead()
        await loadAvatars()
    }

    /// Session events (turn started, finished, waiting on you) land here the
    /// moment Herm sees them, ahead of the next roster poll.
    func updateActivitySignals(
        _ signals: BotActivitySignals, railSessions: [BotSessionSignal]? = nil,
        prompts: [ProfileScopedID: SidebarSessionStatus] = [:]
    ) {
        bannerPrompts = prompts
        railActivitySignals = BotActivitySignals(
            sessions: railSessions ?? signals.sessions, attention: signals.attention,
            scopeProfileID: signals.scopeProfileID)
        activityProjection.replace(signals)
        publishActivity()
    }

    func updateActivitySession(_ signal: BotSessionSignal) {
        let key = ProfileScopedID(
            profileID: signal.profileID ?? railActivitySignals.scopeProfileID, resourceID: signal.id)
        if let index = railActivitySignals.sessions.firstIndex(where: {
            ProfileScopedID(profileID: $0.profileID ?? railActivitySignals.scopeProfileID, resourceID: $0.id) == key
        }) {
            railActivitySignals.sessions[index] = signal
        } else {
            railActivitySignals.sessions.append(signal)
        }
        activityProjection.update(signal)
        publishActivity()
    }

    private func resolveActivity() {
        activityProjection.setRoster(
            inventory.availability == .ready ? inventory.bots : [],
            live: inventory.availability == .ready ? polledSessionStatuses : [:])
        publishActivity()
    }

    private func publishActivity() {
        let board = activityProjection.board
        activityPresentation.update(board)
        updateBannerAttention(board: board)
        railActivityChanges.send()
    }

    private func updateBannerAttention(board: BotActivityBoard) {
        let next = BotActivityEvent.attentionStatuses(board: board, prompts: bannerPrompts)
        guard next != bannerAttention else { return }
        let previous = bannerAttention
        bannerAttention = next
        let current = activityPresentation.banner.filter { !$0.status.requiresInput || next[$0.botID] == $0.status }
        if current != activityPresentation.banner { activityPresentation.banner = current }
        let events = board.order.compactMap { id -> BotActivityEvent? in
            guard let status = next[id], previous[id] != status, let bot = botsByID[id] else { return nil }
            // The last poll can still report waiting after a specific prompt has cleared.
            if status == .needsInput, previous[id] != nil { return nil }
            return BotActivityEvent(botID: id, name: bot.name, status: status)
        }
        if !events.isEmpty { announce(events) }
    }

    private func finishProfileResolution() {
        guard isResolvingProfile else { return }
        isResolvingProfile = false
        let actions = profileReadyActions
        profileReadyActions.removeAll()
        for action in actions { action(selectedProfileID) }
    }

    /// Selects a visible profile by its stable Hermes ID.
    private func resolveSelectedProfile(in roster: BotInventory) {
        guard roster.availability == .ready else { return }
        let visible = roster.bots.filter { !$0.isHidden }
        let candidate = Self.resolvedProfileID(currentSelection: selectedProfileID, visibleBots: visible)
        guard selectedProfileID != candidate else { return }
        selectedProfileID = candidate
        if let candidate {
            defaults.set(candidate, forKey: selectedProfileKey)
        } else {
            defaults.removeObject(forKey: selectedProfileKey)
        }
    }

    static func resolvedProfileID(currentSelection: String?, visibleBots: [BotSummary]) -> String? {
        if let currentSelection {
            // An explicit selection that disappeared must remain unresolved;
            // silently switching profiles would expose another Bot's scope.
            return visibleBots.first(where: { $0.id == currentSelection })?.id
        }
        return visibleBots.first(where: \.isDefault)?.id ?? visibleBots.first?.id
    }

    func selectProfile(_ profileID: String) {
        guard let bot = inventory.bots.first(where: { $0.id == profileID }), !bot.isHidden else { return }
        guard selectedProfileID != bot.id else { return }
        markSeen([selectedProfileID, bot.id].compactMap { $0 })
        selectedProfileID = bot.id
        defaults.set(bot.id, forKey: selectedProfileKey)
    }

    /// Returns true when Hermes accepted the new profile; the roster is
    /// refreshed from Hermes rather than optimistically patched.
    func createBot(
        name: String, title: String, description: String, cloneFrom: String? = nil, skipsSkills: Bool = false
    ) async -> Bool {
        guard canCreateBots, let service else {
            botCreationError = "Bot Mode requires a Hermes runtime with profile support."
            return false
        }
        guard isCreatingBot == false else { return false }
        isCreatingBot = true
        creationAdmissionUnconfirmed = false
        defer { isCreatingBot = false }
        do {
            _ = try await service.create(
                name: name, title: title.isEmpty ? nil : title, description: description.isEmpty ? nil : description,
                cloneFrom: cloneFrom, skipsSkills: skipsSkills)
            botCreationError = nil
            partialCreatedBotID = nil
            await refreshNow()
            return true
        } catch let partial as BotCreationPartialError {
            partialCreatedBotID = partial.profileID
            botCreationError = "Created \(partial.profileID), but its role could not be saved. Retry to finish setup."
            await refreshNow()
            return false
        } catch {
            creationAdmissionUnconfirmed = true
            botCreationError =
                "Creation could not be confirmed. Check the Hermes roster before starting another request."
            return false
        }
    }

    func finishBotRole(profileID: String, title: String) async -> Bool {
        guard partialCreatedBotID == profileID, let service, !isCreatingBot else { return false }
        isCreatingBot = true
        defer { isCreatingBot = false }
        do {
            try await service.setAndConfirmRosterTitle(profileID: profileID, title: title)
            partialCreatedBotID = nil
            botCreationError = nil
            await refreshNow()
            return true
        } catch {
            botCreationError = "Created \(profileID), but its role could not be saved. Retry to finish setup."
            return false
        }
    }

    // MARK: Parity state: avatars, detail editing, routines

    @Published private(set) var routines: [BotRoutine] = []
    @Published private(set) var isLoadingRoutines = false
    @Published private(set) var removingRoutineID: String?
    @Published var routineRemovalError: String?
    @Published private(set) var isImageGenerationAvailable = false

    var visibleBots: [BotSummary] {
        filteredBots.filter { !$0.isHidden }
    }

    var hiddenBots: [BotSummary] {
        filteredBots.filter(\.isHidden)
    }

    var activeNowBots: [BotSummary] {
        inventory.bots.filter { $0.isRecentlyActive || activity.isBusy($0.id) }
    }

    /// Reasoning effort and fallback chain per bot for the roster cards;
    /// cached, `force` re-reads (after a profile edit).
    @Published private(set) var runtimeConfigs: [String: BotRuntimeConfig] = [:]

    @Published private(set) var capabilityCounts: [String: BotCapabilityCounts] = [:]
    /// Each profile's configured model from `profiles.describe`, which answers well before the config read.
    @Published private(set) var configuredModels: [String: BotRuntimeConfig.ModelRef] = [:]
    /// Profiles whose config read failed, so a card shows unavailable rather than loading forever.
    @Published private(set) var runtimeConfigUnavailable: Set<String> = []

    func loadRuntimeConfigs(force: Bool = false) async {
        guard inventory.availability == .ready, let service else { return }
        let ids = inventory.bots.map(\.id).filter { force || runtimeConfigs[$0] == nil }
        // Details first, all at once: Hermes pools `profiles.describe`, and it carries the model and counts.
        await withTaskGroup(of: (String, BotProfileDetail?).self) { group in
            for id in ids { group.addTask { (id, try? await service.profileDetail(profileID: id)) } }
            for await (id, detail) in group {
                guard let detail else { continue }
                capabilityCounts[id] = BotCapabilityCounts(detail)
                if let model = detail.model, !model.isEmpty {
                    configuredModels[id] = .init(provider: detail.provider ?? "", model: model)
                }
            }
        }
        // ponytail: one at a time; Hermes serializes profile-scoped config reads behind one lock anyway.
        for id in ids {
            if let config = await service.runtimeConfig(profileID: id) {
                runtimeConfigs[id] = config
                runtimeConfigUnavailable.remove(id)
            } else {
                runtimeConfigUnavailable.insert(id)
            }
        }
    }

    func loadAvatars() async {
        guard inventory.availability == .ready, let service else { return }
        for bot in inventory.bots where bot.hasAvatar && avatarImages[bot.id] == nil {
            if let data = await service.avatarImageData(profileID: bot.id),
                inventory.availability == .ready, botsByID[bot.id]?.hasAvatar == true
            {
                avatarImages[bot.id] = data
                unavailableAvatarIDs.remove(bot.id)
            } else {
                unavailableAvatarIDs.insert(bot.id)
            }
        }
    }

    /// The Bot has an avatar Hermes has not served yet, so a stand-in face would be wrong.
    func isAvatarPending(_ bot: BotSummary) -> Bool {
        bot.hasAvatar && avatarImages[bot.id] == nil && !unavailableAvatarIDs.contains(bot.id)
    }

    /// Fills missing avatars, or with `all` re-renders every Bot's Herm face
    /// (uploads included). Faces derive from the profile ID, so rerunning is
    /// safe and refreshes saved faces to the current design.
    func populateAvatars(
        all: Bool = false, includeAccessories: Bool? = nil, appearances: BotAppearanceStore = .shared
    ) async -> String {
        guard capabilityAvailable, let service else { return "Bot Mode is unavailable." }
        let targets = all ? inventory.bots : inventory.bots.filter { !$0.hasAvatar && !$0.hasCustomAvatar }
        if targets.isEmpty { return all ? "There are no Bots to update." : "Every Bot already has an avatar." }
        var saved = 0
        var failure: String?
        var changedAccessories = false
        for bot in targets {
            do {
                var accessory = bot.liveFaceAccessory
                if let includeAccessories {
                    let needsUpdate =
                        includeAccessories
                        ? bot.faceAccessory == nil || bot.faceAccessoriesDisabled : accessory != .none
                    if needsUpdate {
                        accessory = try await service.configureGenerationAccessory(
                            profileID: bot.id, enabled: includeAccessories)
                        changedAccessories = true
                    }
                }
                // Save the face the agent shows: its own appearance, else the selected default.
                let appearance = appearances.appearance(for: bot.id)
                guard let png = BotFaceMark.png(id: bot.id, accessory: accessory, appearance: appearance) else {
                    failure = "Could not render the avatar for \(bot.name)."
                    continue
                }
                try await service.setAvatar(
                    profileID: bot.id, dataURL: "data:image/png;base64," + png.base64EncodedString())
                avatarImages[bot.id] = png
                saved += 1
            } catch {
                failure = error.localizedDescription
            }
        }
        if saved > 0 || changedAccessories {
            // A poll that started before generation can still carry the old accessory choice.
            while (isRefreshing || isPolling) && !Task.isCancelled { await waitForInventoryRead() }
            await refreshNow(force: true)
        }
        return "Created \(saved) of \(targets.count) avatars." + (failure.map { " \($0)" } ?? "")
    }

    func checkImageGeneration() async {
        guard capabilityAvailable, let service else { return }
        isImageGenerationAvailable = await service.isImageGenerationAvailable()
    }

    func generateAvatar(prompt: String) async throws -> String {
        guard capabilityAvailable, let service else {
            throw NSError(
                domain: "HermesBots", code: 0, userInfo: [NSLocalizedDescriptionKey: "Bot Mode is unavailable."])
        }
        return try await service.generateAvatarImage(prompt: prompt)
    }

    func setAvatar(profileID: String, dataURL: String) async throws {
        guard capabilityAvailable, let service else { return }
        try await service.setAvatar(profileID: profileID, dataURL: dataURL)
        avatarImages[profileID] = nil
        await refreshNow(force: true)
    }

    func clearAvatar(profileID: String) async throws {
        guard capabilityAvailable, let service else { return }
        try await service.clearAvatar(profileID: profileID)
        avatarImages[profileID] = nil
        await refreshNow(force: true)
    }

    func loadRoutines() async {
        guard capabilityAvailable, let service, !isLoadingRoutines else { return }
        isLoadingRoutines = true
        let refreshed = await service.listRoutines()
        if capabilityAvailable { routines = refreshed }
        isLoadingRoutines = false
    }

    func loadBotDeletionCapability() async {
        guard let service else { return }
        let supported = await HermesCapabilityService().probeProfileDeletion(client: service.integrationClient)
        guard self.service === service else { return }
        supportsBotDeletion = supported
    }

    func canDeleteBot(_ bot: BotSummary) -> Bool {
        supportsBotDeletion && capabilityAvailable && inventory.availability == .ready
            && deletingBotID == nil && !bot.isDefault && bot.id.lowercased() != "default"
            && botsByID[bot.id] != nil
    }

    @discardableResult
    func deleteBot(_ bot: BotSummary) async -> Bool {
        guard deletingBotID == nil else { return false }
        guard canDeleteBot(bot), let service else {
            botDeletionError =
                "This Bot cannot be deleted. The default Bot is protected; other Bots require Hermes profile delete support."
            return false
        }
        deletingBotID = bot.id
        botDeletionError = nil
        defer { deletingBotID = nil }
        var succeeded = false
        do {
            try await service.delete(profileID: bot.id)
            succeeded = true
        } catch {
            botDeletionError = HermesDiagnosticsService.safeSummary(
                Self.mutationDiagnostic(for: error, noun: "delete the Bot"))
        }
        // Reconcile even a failed command: Hermes may have deleted the profile
        // but reported pending routing cleanup. Never remove it optimistically.
        while isRefreshing || isPolling { await waitForInventoryRead(cancellable: false) }
        await refreshNow(force: true)
        if succeeded, botsByID[bot.id] != nil {
            inventory = BotInventory(
                availability: .stale, bots: inventory.bots,
                diagnostic: "Bot deletion completed. Refresh the roster to verify the remaining Bots.",
                isPluginEnabled: inventory.isPluginEnabled)
        }
        if !succeeded, inventory.availability == .ready, botsByID[bot.id] == nil {
            botDeletionError =
                "The Bot is no longer in the Hermes roster, but Hermes reported a problem during deletion. \(botDeletionError ?? "Refresh the roster before retrying.")"
        }
        await loadRoutines()
        return succeeded
    }

    func setHidden(_ hidden: Bool, for bot: BotSummary) async {
        guard capabilityAvailable, let service else { return }
        do {
            try await service.setRosterMeta(profileID: bot.id, title: nil, hidden: hidden)
        } catch {
            DockActionErrorCenter.shared.report("Could not update Bot visibility", error: error)
        }
        await refreshNow()
    }

    /// Throws so the caller can roll back its optimistic placement.
    func setSection(id: String?, name: String?, for botID: String) async throws {
        guard capabilityAvailable, let service else { throw CocoaError(.featureUnsupported) }
        try await service.setRosterSection(profileID: botID, id: id, name: name)
    }

    func duplicateBot(_ bot: BotSummary, newName: String) async -> Bool {
        guard capabilityAvailable, let service else { return false }
        creationAdmissionUnconfirmed = false
        partialCreatedBotID = nil
        do {
            try await service.duplicate(profileID: bot.id, newName: newName, title: bot.title)
            partialCreatedBotID = nil
            await refreshNow()
            return true
        } catch let partial as BotCreationPartialError {
            partialCreatedBotID = partial.profileID
            botCreationError = "Created \(partial.profileID), but its role could not be saved. Retry to finish setup."
            await refreshNow()
            return false
        } catch {
            creationAdmissionUnconfirmed = true
            botCreationError =
                "Duplication could not be confirmed. Check the Hermes roster before starting another request."
            return false
        }
    }

    func createRoutine(for bot: BotSummary, title: String, schedule: String, prompt: String) async -> Bool {
        guard capabilityAvailable, let service else { return false }
        do {
            try await service.createRoutine(profileID: bot.id, title: title, schedule: schedule, prompt: prompt)
            await loadRoutines()
            return true
        } catch {
            botCreationError = Self.mutationDiagnostic(for: error, noun: "create the routine")
            return false
        }
    }

    @discardableResult
    func removeRoutine(_ routine: BotRoutine) async -> Bool {
        guard capabilityAvailable, let service, removingRoutineID == nil else { return false }
        removingRoutineID = routine.id
        routineRemovalError = nil
        defer { removingRoutineID = nil }
        do {
            try await service.removeRoutine(jobName: routine.jobName)
            await loadRoutines()
            return true
        } catch {
            routineRemovalError = Self.mutationDiagnostic(for: error, noun: "remove the routine")
            return false
        }
    }

    func clearRoutineRemovalError() {
        routineRemovalError = nil
    }

    func profileDetail(for bot: BotSummary) async -> BotProfileDetail? {
        guard capabilityAvailable, let service else { return nil }
        var detail = try? await service.profileDetail(profileID: bot.id)
        detail?.title = bot.title ?? ""
        return detail
    }

    func runtimeConfig(for bot: BotSummary) async -> BotRuntimeConfig? {
        await service?.runtimeConfig(profileID: bot.id)
    }

    /// `nil` on success, otherwise the user-facing reason.
    func setFallbacks(_ fallbacks: [BotRuntimeConfig.ModelRef], for bot: BotSummary) async -> String? {
        guard capabilityAvailable, let service else { return "Bot Mode is unavailable." }
        do {
            try await service.setFallbacks(profileID: bot.id, fallbacks)
            return nil
        } catch {
            return Self.mutationDiagnostic(for: error, noun: "save the fallback models")
        }
    }

    /// `nil` on success, otherwise the user-facing reason.
    func setRuntimeLimits(_ runtime: BotRuntimeConfig, for bot: BotSummary) async -> String? {
        guard capabilityAvailable, let service else { return "Bot Mode is unavailable." }
        do {
            try await service.setRuntimeLimits(
                profileID: bot.id, reasoning: runtime.reasoningEffort ?? "",
                contextLength: runtime.contextLength ?? 0, compression: runtime.compressionThreshold ?? 0)
            return nil
        } catch {
            return Self.mutationDiagnostic(for: error, noun: "save the reasoning and context settings")
        }
    }

    func modelOptions(for bot: BotSummary) async -> [(provider: String, models: [String])] {
        guard capabilityAvailable, let service else { return [] }
        return (try? await service.modelOptions(profileID: bot.id)) ?? []
    }

    /// Models a new bot can start on: the clone source's, else the default profile's.
    func newBotModelOptions(cloneFrom: String) async -> [(provider: String, models: [String])] {
        guard capabilityAvailable, let service else { return [] }
        let source = cloneFrom.isEmpty ? (bots.first(where: \.isDefault)?.id ?? "default") : cloneFrom
        return (try? await service.modelOptions(profileID: source)) ?? []
    }

    func setModel(profileID: String, provider: String, model: String, confirm: Bool) async -> ProfileEditResult {
        guard capabilityAvailable, let service else { return .failed("Bot Mode is unavailable.") }
        do {
            switch try await service.setModel(
                profileID: profileID, provider: provider, model: model, confirmExpensiveModel: confirm)
            {
            case .applied:
                await refreshNow()
                return .applied
            case .needsConfirmation(let message):
                return .needsConfirmation(message)
            }
        } catch {
            return .failed(Self.mutationDiagnostic(for: error, noun: "set the model"))
        }
    }

    /// `failed` must never be presented to the user as a model confirmation.
    func applyProfileEdit(
        _ detail: BotProfileDetail, confirmExpensiveModel: Bool, faceAccessory: HermFaceAccessory? = nil,
        displayName: String? = nil
    ) async -> ProfileEditResult {
        guard capabilityAvailable, let service else { return .failed("Bot Mode is unavailable.") }
        do {
            switch try await service.applyProfileEdit(
                profileID: detail.id, title: detail.title, description: detail.description,
                soul: detail.soul, provider: detail.provider, model: detail.model,
                disabledSkills: detail.skills.filter { !$0.enabled }.map(\.id),
                enabledToolsets: detail.toolsetsPinned ? detail.toolsets.filter(\.enabled).map(\.id) : nil,
                enabledMCPServers: detail.mcpServers.filter(\.enabled).map(\.id),
                confirmExpensiveModel: confirmExpensiveModel, faceAccessory: faceAccessory, displayName: displayName
            ) {
            case .applied:
                if displayName != nil {
                    while (isRefreshing || isPolling) && !Task.isCancelled { await waitForInventoryRead() }
                }
                await refreshNow(force: faceAccessory != nil || displayName != nil)
                await loadAvatars()
                return .applied
            case .needsConfirmation(let message):
                return .needsConfirmation(message)
            }
        } catch {
            return .failed(Self.mutationDiagnostic(for: error, noun: "profile"))
        }
    }

    enum ProfileEditResult: Equatable {
        case applied
        case needsConfirmation(String)
        case failed(String)
    }

    private static func mutationDiagnostic(for error: Error, noun: String) -> String {
        let message =
            (error as NSError).userInfo[NSLocalizedDescriptionKey] as? String ?? (error as NSError).localizedDescription
        return "Hermes could not \(noun). \(message)"
    }
}
