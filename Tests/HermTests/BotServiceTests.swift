import Combine
import Foundation
import Observation
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct BotServiceTests {
    @Test func failedRosterRefreshInvalidatesFinishedWithoutAffectingPeerOrNewerEvent() async throws {
        let result: [String: Any] = [
            "profiles": [["name": "bot", "chat": ["id": "main"]]], "sessions": [],
        ]
        let client = BotFixtureClient(result: result)
        let peerClient = BotFixtureClient(result: result)
        let model = BotModeModel()
        let peer = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        peer.bind(to: peerClient, capabilityAvailable: true)
        await model.refreshNow(force: true)
        await peer.refreshNow(force: true)
        let chat = try #require(model.bots.first?.chat)
        model.canonicalChatActivity.record(sessionID: "main", profileID: "bot", state: .finished)
        peer.canonicalChatActivity.record(sessionID: "main", profileID: "bot", state: .finished)
        client.failingMethod = "profiles.list"
        await model.refreshNow(force: true)
        #expect(model.inventory.availability == .ready)
        #expect(model.canonicalChatActivity.status(for: chat) == nil)
        #expect(peer.canonicalChatActivity.status(for: chat) == .finished)

        model.canonicalChatActivity.record(sessionID: "main", profileID: "bot", state: .finished)
        let (started, startedSignal) = AsyncStream<Void>.makeStream()
        let (release, releaseSignal) = AsyncStream<Void>.makeStream()
        client.onProfileRequest = {
            startedSignal.yield(())
            for await _ in release { break }
        }
        let refresh = Task { await model.refreshNow(force: true) }
        var iterator = started.makeAsyncIterator()
        await iterator.next()
        model.canonicalChatActivity.record(sessionID: "main", profileID: "bot", state: .running)
        releaseSignal.yield(())
        await refresh.value
        startedSignal.finish()
        releaseSignal.finish()
        #expect(model.canonicalChatActivity.status(for: chat) == .running)
        #expect(peer.canonicalChatActivity.status(for: chat) == .finished)
    }

    @Test func canonicalBotActivityRejectsStalePollAndOtherOwners() {
        let activity = CanonicalBotChatActivity()
        let peer = CanonicalBotChatActivity()
        let chat = BotChatReference(sessionID: "main", profileID: "bot")
        activity.setChats([chat])
        peer.setChats([chat])
        let oldPoll = activity.revision
        activity.record(sessionID: "worker", profileID: "bot", state: .running)
        #expect(activity.status(for: chat) == nil)
        activity.record(sessionID: "main", profileID: "other", state: .running)
        #expect(activity.status(for: chat) == nil)
        activity.record(sessionID: "main", profileID: "bot", state: .running)
        activity.record(sessionID: "main", profileID: "bot", state: .finished)
        activity.applyPoll(["main": .working], succeeded: true, startedAt: oldPoll)
        #expect(activity.status(for: chat) == .finished)
        #expect(peer.status(for: chat) == nil)
        activity.record(sessionID: "main", profileID: "bot", state: .running)
        #expect(activity.status(for: chat) == .running)
        let currentPoll = activity.revision
        activity.applyPoll([:], succeeded: false, startedAt: currentPoll)
        #expect(activity.status(for: chat) == nil)
        activity.record(sessionID: "main", profileID: "bot", state: .running)
        activity.record(sessionID: "main", profileID: "bot", state: nil)
        #expect(activity.status(for: chat) == nil)
        activity.record(sessionID: "main", profileID: "bot", state: .finished)
        activity.reset()
        #expect(activity.status(for: chat) == nil)
    }

    @Test func botRosterUsesPlaceholderForMissingMessagePreview() {
        #expect(BotRosterPresentation.chatPreview(nil) == "No message yet")
        #expect(BotRosterPresentation.chatPreview("") == "No message yet")
        #expect(BotRosterPresentation.chatPreview(" \n ") == "No message yet")
        #expect(BotRosterPresentation.chatPreview("Review complete") == "Review complete")
    }

    @Test func routineRosterReadersSharePowerFloorButForceAndReconnectBypassIt() async {
        let client = BotFixtureClient(result: ["profiles": [["name": "sample"]]])
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        model.routineInventoryInterval = { 30 }
        let start = Date()
        for seconds in [0, 10, 15, 20, 30] {
            await model.refreshNow(minimumInterval: 10, now: start.addingTimeInterval(Double(seconds)))
        }
        #expect(client.methods.filter { $0 == "profiles.list" }.count == 2)
        await model.refreshNow(force: true, minimumInterval: 15, now: start.addingTimeInterval(31))
        model.invalidateInventoryInterval()
        await model.refreshNow(minimumInterval: 15, now: start.addingTimeInterval(32))
        #expect(client.methods.filter { $0 == "profiles.list" }.count == 4)
    }

    @Test func notchBackgroundProbeRecoversMalformedRoster() async {
        let client = BotFixtureClient(result: ["profiles": "malformed"])
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: false)
        let start = Date(timeIntervalSinceReferenceDate: 100)
        await model.refreshNow(probeCapability: true, minimumInterval: 15, now: start)
        #expect(model.inventory.availability == .malformed)
        client.result = ["profiles": [["name": "research"]]]
        await model.refreshNow(probeCapability: true, minimumInterval: 15, now: start.addingTimeInterval(14))
        #expect(client.methods.filter { $0 == "profiles.list" }.count == 1)
        await model.refreshNow(probeCapability: true, minimumInterval: 15, now: start.addingTimeInterval(15))
        #expect(client.methods.filter { $0 == "profiles.list" }.count == 2)
        #expect(model.inventory.availability == .ready)
        #expect(model.bots.map(\.id) == ["research"])
    }

    @Test func notchProbeSharesInFlightRefreshWithoutSpinner() async {
        let client = BotFixtureClient(result: ["profiles": [["name": "research"]]])
        let (started, signalStarted) = AsyncStream<Void>.makeStream()
        let (release, signalRelease) = AsyncStream<Void>.makeStream()
        client.onProfileRequest = {
            signalStarted.yield(())
            for await _ in release { break }
        }
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: false)
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let first = Task { await model.refreshNow(probeCapability: true, minimumInterval: 15, now: start) }
        var iterator = started.makeAsyncIterator()
        await iterator.next()
        #expect(!model.isRefreshing)
        await model.refreshNow(probeCapability: true, minimumInterval: 15, now: start.addingTimeInterval(30))
        await model.refreshNow(force: true, now: start.addingTimeInterval(30))
        #expect(client.methods.filter { $0 == "profiles.list" }.count == 1)
        #expect(!model.isRefreshing)
        signalRelease.yield(())
        await first.value
        signalRelease.finish()
        signalStarted.finish()
        #expect(model.inventory.availability == .ready)
    }

    @Test func voiceRosterDeadlineIncludesThePollItStarts() async {
        let client = BotFixtureClient(result: ["profiles": [["name": "research"]]])
        let (release, signalRelease) = AsyncStream<Void>.makeStream()
        client.onProfileRequest = {
            for await _ in release { break }
        }
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: false)
        // Let a broken implementation finish and fail the expectation instead of hanging the suite.
        let watchdog = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            signalRelease.finish()
        }
        defer { watchdog.cancel() }
        #expect(await model.readyRoster(timeout: .milliseconds(10)).isEmpty)
        #expect(client.methods.contains("profiles.list"))
        #expect(!model.isRefreshing)
        signalRelease.finish()
        #expect(await model.readyRoster().map(\.id) == ["research"])
        #expect(client.methods.filter { $0 == "profiles.list" }.count == 1)
    }

    @Test func backgroundPollPublishesAChangedRosterOnlyAfterInputSettles() async {
        let client = BotFixtureClient(result: ["profiles": [["name": "research"]]])
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        await model.refreshNow(force: true)
        client.result = ["profiles": [["name": "research"], ["name": "writer"]]]
        var heldRosters: [[String]] = []
        model.inputIdle = { [unowned model] in heldRosters.append(model.bots.map(\.id)) }
        await model.refreshNow()
        #expect(heldRosters == [["research"]])
        #expect(model.bots.map(\.id) == ["research", "writer"])
        // Someone is waiting on a forced refresh, so it never holds back.
        await model.refreshNow(force: true)
        #expect(heldRosters.count == 1)
    }

    @Test func voiceRosterWaitersTimeOutOrCancelIndependentlyOfThePoll() async {
        let client = BotFixtureClient(result: ["profiles": [["name": "research"]]])
        let (started, signalStarted) = AsyncStream<Void>.makeStream()
        let (release, signalRelease) = AsyncStream<Void>.makeStream()
        client.onProfileRequest = {
            signalStarted.yield(())
            for await _ in release { break }
        }
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        let poll = Task { await model.refreshNow() }
        var iterator = started.makeAsyncIterator()
        await iterator.next()
        let waiting = Task { await model.readyRoster() }
        let cancelled = Task { await model.readyRoster() }
        #expect(await model.readyRoster(timeout: .milliseconds(10)).isEmpty)
        cancelled.cancel()
        #expect(await cancelled.value.isEmpty)
        signalRelease.finish()
        signalStarted.finish()
        await poll.value
        #expect(await waiting.value.map(\.id) == ["research"])
        #expect(client.methods.filter { $0 == "profiles.list" }.count == 1)
    }

    @Test func sharedRefreshSkipsRecentAttemptAndRetriesFailure() async {
        let client = BotFixtureClient(result: ["profiles": [["name": "research"]]])
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        let start = Date(timeIntervalSinceReferenceDate: 100)
        await model.refreshNow(minimumInterval: 15, now: start)
        #expect(client.methods.filter { $0 == "profiles.list" }.count == 1)
        await model.refreshNow(minimumInterval: 15, now: start.addingTimeInterval(14))
        #expect(client.methods.filter { $0 == "profiles.list" }.count == 1)
        client.failingMethod = "profiles.list"
        await model.refreshNow(minimumInterval: 15, now: start.addingTimeInterval(15))
        #expect(model.bots.count == 1)
        await model.refreshNow(minimumInterval: 15, now: start.addingTimeInterval(29))
        #expect(client.methods.filter { $0 == "profiles.list" }.count == 2)
        client.failingMethod = nil
        await model.refreshNow(minimumInterval: 15, now: start.addingTimeInterval(30))
        #expect(client.methods.filter { $0 == "profiles.list" }.count == 3)
        await model.refreshNow(force: true, minimumInterval: 15, now: start.addingTimeInterval(30))
        await model.refreshNow(now: start.addingTimeInterval(30))
        #expect(client.methods.filter { $0 == "profiles.list" }.count == 5)
    }

    @Test func workspaceSharesThePendingRosterAndStartsBeforeLiveStatusFinishes() async {
        let profileKey = "hermes.dock.selected-profile.v1"
        let previousProfile = UserDefaults.standard.object(forKey: profileKey)
        UserDefaults.standard.set("startup-bot", forKey: profileKey)
        defer { UserDefaults.standard.set(previousProfile, forKey: profileKey) }
        let client = BotFixtureClient(result: ["profiles": [["name": "startup-bot"]]])
        let (rosterStarted, signalRoster) = AsyncStream<Void>.makeStream()
        let (rosterRelease, releaseRoster) = AsyncStream<Void>.makeStream()
        let (statusStarted, signalStatus) = AsyncStream<Void>.makeStream()
        let (statusRelease, releaseStatus) = AsyncStream<Void>.makeStream()
        client.onProfileRequest = {
            signalRoster.yield(())
            for await _ in rosterRelease { break }
        }
        client.onLiveSessionsRequest = {
            signalStatus.yield(())
            for await _ in statusRelease { break }
        }
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        let refresh = Task { await model.refreshNow() }
        var roster = rosterStarted.makeAsyncIterator()
        await roster.next()

        var resolved: [String?] = []
        await model.refreshNow(force: true) { resolved.append($0) }
        #expect(resolved.isEmpty)
        releaseRoster.yield(())
        var status = statusStarted.makeAsyncIterator()
        await status.next()

        #expect(resolved == ["startup-bot"])
        #expect(client.methods.filter { $0 == "profiles.list" }.count == 1)
        releaseStatus.yield(())
        await refresh.value
        #expect(model.selectedProfileID == "startup-bot")
    }

    @Test func orbFacesRequireExplicitlyEnabledPlugin() async {
        let client = BotFixtureClient(result: ["profiles": [["name": "research"], ["name": "writer"]]])
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        #expect(model.orbHermFaceID(profileID: "research") == nil)
        await model.refreshNow(force: true)
        // A working roster alone is not confirmation that the plugin is on.
        #expect(model.inventory.availability == .ready)
        #expect(model.orbHermFaceID(profileID: "research") == nil)
        for status in ["enabled", "disabled", "enabled", "error"] {
            client.stubNextResult = ["plugins": [["key": "hermes-bots", "status": status]]]
            await model.refreshNow(force: true)
            #expect(model.orbHermFaceID(profileID: "research") == (status == "enabled" ? "research" : nil))
            #expect(model.orbHermFaceID(profileID: "writer") == (status == "enabled" ? "writer" : nil))
            if status == "enabled" {
                #expect(model.orbHermFaceID(profileID: nil) == model.selectedProfileID)
            }
        }
        // Unknown plugin state must hide the face again, even after enabling.
        client.stubNextResult = ["plugins": [["key": "hermes-bots", "status": "enabled"]]]
        await model.refreshNow(force: true)
        await model.refreshNow(force: true)
        #expect(model.orbHermFaceID(profileID: "research") == nil)
    }

    @Test func builtInBotModeShowsOrbFaceWithoutPluginRow() async {
        let client = BotFixtureClient(result: ["profiles": [["name": "research"]]])
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        client.stubNextResult = ["plugins": [["key": "platforms/qqbot", "status": "enabled"]]]
        await model.refreshNow(force: true)
        #expect(model.orbHermFaceID(profileID: "research") == "research")
    }

    @Test func unavailableRosterRetainsBotsButClearsUnconfirmedOrbFace() async {
        let client = BotFixtureClient(result: ["profiles": [["name": "research"]]])
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        client.stubNextResult = ["plugins": [["key": "hermes-bots", "status": "enabled"]]]
        await model.refreshNow(force: true)
        #expect(model.orbHermFaceID(profileID: "research") == "research")
        client.failingMethod = "profiles.list"
        await model.refreshNow(force: true)
        #expect(model.bots.count == 1)
        #expect(model.orbHermFaceID(profileID: "research") == nil)
    }

    @Test func disabledPluginClearsRosterAndBlocksCreation() async {
        let client = BotFixtureClient(result: ["profiles": [["name": "research"]]])
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        await model.refreshNow(force: true)
        #expect(model.bots.count == 1)
        client.stubNextResult = ["plugins": [["key": "hermes-bots", "status": "disabled"]]]
        await model.refreshNow(force: true)
        #expect(model.inventory.availability == .unsupported)
        #expect(model.botsByID.isEmpty)
        #expect(model.avatarImages.isEmpty)
        #expect(!model.canCreateBots)
        #expect(client.methods.last == "plugins.manage")
        #expect(await model.createBot(name: "blocked", title: "", description: "") == false)
        await model.refreshNow(force: true)
        #expect(model.inventory.availability == .ready)
    }

    @Test func missingRosterDoesNotFetchLiveSessions() async {
        let client = BotFixtureClient(result: [:])
        let inventory = await BotService(client: client).list()
        #expect(inventory.availability == .malformed)
        #expect(client.methods == ["plugins.manage", "profiles.list"])
    }

    @Test func populatePreservesExistingAndCustomAvatarsEvenWhenAssetsCannotLoad() async {
        let client = BotFixtureClient(result: [
            "profiles": [
                ["name": "uploaded", "has_avatar": true],
                ["name": "custom", "has_avatar": false, "ui_meta": ["hermes-bots": ["custom": true]]],
            ]
        ])
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        await model.refreshNow(force: true)
        _ = await model.populateAvatars()
        #expect(!client.methods.contains("profiles.set_asset"))
    }

    @Test func regenerateAllRerendersEveryAvatarIncludingUploads() async {
        let client = BotFixtureClient(result: [
            "profiles": [
                ["name": "uploaded", "has_avatar": true],
                ["name": "custom", "has_avatar": true, "ui_meta": ["hermes-bots": ["custom": true]]],
            ]
        ])
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        await model.refreshNow(force: true)
        _ = await model.populateAvatars(all: true)
        #expect(client.methods.filter { $0 == "profiles.set_asset" }.count == 2)
    }

    @Test func savedTintedAccessoryStillDrawsLive() throws {
        let id = "pilot"
        let image = try #require(BotFaceMark.still(id: id, design: .tinted, accessory: .beret).cgImage)
        let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        #expect(png != BotFaceMark.png(id: id, accessory: .beret))
        #expect(BotAvatarView.matchesHermFace(png, id: id))
    }

    @Test(arguments: [true, false])
    func generatedPNGsHonorAccessoryOption(includeAccessories: Bool) async throws {
        let suite = "BotServiceTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let appearances = BotAppearanceStore(defaults: defaults)
        appearances["pilot"] = .herm  // Wave wears the beret. The other profile inherits Blink.
        let client = BotFixtureClient(result: [
            "profiles": [
                ["name": "pilot", "ui_meta": ["hermes-bots": ["hermFaceAccessory": "beret"]]],
                ["name": "zephyr", "ui_meta": ["hermes-bots": ["hermFaceAccessory": "none"]]],
            ]
        ])
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        await model.refreshNow(force: true)
        _ = await model.populateAvatars(includeAccessories: includeAccessories, appearances: appearances)

        let writes = zip(client.methods, client.paramsList).filter { $0.0 == "profiles.set_asset" }
        #expect(writes.count == 2)
        let configurations = zip(client.methods, client.paramsList).filter { $0.0 == "profiles.configure" }
        #expect(configurations.count == (includeAccessories ? 0 : 1))
        if let update = configurations.first?.1 {
            let meta = (update["ui_meta"] as? [String: Any])?["hermes-bots"] as? [String: Any]
            #expect(update["name"] as? String == "pilot")
            #expect(meta?["hermFaceAccessoriesDisabled"] as? Bool == true)
            #expect(meta?["hermFaceAccessory"] as? String == "beret")
        }
        for (_, params) in writes {
            let id = try #require(params["name"] as? String)
            let png = try #require((params["data"] as? String).flatMap(BotService.decodeDataURL))
            let accessory: HermFaceAccessory = includeAccessories && id == "pilot" ? .beret : .none
            let image = try #require(NSBitmapImageRep(data: png))
            let appearance: BotAppearance = id == "pilot" ? .herm : .scout
            let expectedPNG = try #require(BotFaceMark.png(id: id, accessory: accessory, appearance: appearance))
            let expected = try #require(NSBitmapImageRep(data: expectedPNG))
            // The beret covers transparent pixels along this row on the Pilot fixture.
            for x in [56, 96, 104] {
                let alpha = try #require(image.colorAt(x: x, y: 18)).alphaComponent
                let expectedAlpha = try #require(expected.colorAt(x: x, y: 18)).alphaComponent
                #expect(abs(alpha - expectedAlpha) < 0.1)
            }
        }
        #expect(model.botsByID["pilot"]?.faceAccessory == .beret)
    }

    @Test(arguments: [true, false])
    func regeneratingAnUnconfiguredBotAssignsAnAccessoryOnlyWhenEnabled(includeAccessories: Bool) async throws {
        let client = MetadataFixtureClient()
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        await model.refreshNow(force: true)
        let initialBot = try #require(model.botsByID["research"])
        #expect(initialBot.faceAccessory == nil)
        #expect(initialBot.liveFaceAccessory != .none)
        #expect(client.configured == nil)

        let result = await model.populateAvatars(all: true, includeAccessories: includeAccessories)
        #expect(result == "Created 1 of 1 avatars.")
        let refreshed = try #require(model.botsByID["research"])
        #expect(refreshed.sectionID == "team")
        if includeAccessories {
            let choice = try #require(refreshed.faceAccessory)
            #expect(choice == initialBot.liveFaceAccessory)
            #expect((client.configured?["ui_meta_expected_revisions"] as? [String: Int])?["hermes-bots"] == 4)
            #expect(refreshed.liveFaceAccessory == initialBot.liveFaceAccessory)
        } else {
            #expect(refreshed.faceAccessory == nil)
            #expect(refreshed.liveFaceAccessory == .none)
        }
    }

    @Test func bulkGenerationCanHideAndRestoreASavedAccessory() async throws {
        let client = MetadataFixtureClient()
        try await BotService(client: client).setRosterMeta(
            profileID: "research", title: nil, hidden: nil, faceAccessory: .beret)
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        await model.refreshNow(force: true)
        _ = await model.populateAvatars(all: true, includeAccessories: false)
        let hidden = try #require(model.botsByID["research"])
        #expect(hidden.liveFaceAccessory == .none)
        #expect(hidden.faceAccessory == .beret)
        #expect(hidden.sectionID == "team")

        _ = await model.populateAvatars(all: true, includeAccessories: true)
        #expect(model.botsByID["research"]?.liveFaceAccessory == .beret)
    }

    @Test func parsesRuntimeConfigFallbackChain() {
        let runtime = BotService.parseRuntimeConfig([
            "model": ["default": "gpt-6.1-sol", "provider": "openai-codex", "context_length": 200000],
            "fallback_providers": [
                ["provider": "anthropic", "model": "claude-opus-5-5"], ["provider": "", "model": "x"],
            ],
            "fallback_model": ["provider": "anthropic", "model": "claude-opus-5-5"],
            "agent": ["reasoning_effort": "high"],
            "compression": ["threshold_tokens": 150000],
        ])
        #expect(runtime.fallbacks == [.init(provider: "anthropic", model: "claude-opus-5-5")])
        #expect(runtime.contextLength == 200000)
        #expect(runtime.reasoningEffort == "high")
        #expect(runtime.compressionThreshold == 150000)
        #expect(runtime.model == .init(provider: "openai-codex", model: "gpt-6.1-sol"))
        #expect(
            BotService.parseRuntimeConfig(["model": "bare-model"]).model == .init(provider: "", model: "bare-model"))
        #expect(BotService.parseRuntimeConfig(["model": ["default": ""]]).model == nil)
        #expect(BotService.parseRuntimeConfig([:]) == BotRuntimeConfig())
    }

    @Test func fallbackEditWritesProfileScopedChainAndBlanksLegacyKey() async throws {
        let client = BotFixtureClient(result: [:])
        try await BotService(client: client).setFallbacks(
            profileID: "quill",
            [
                .init(provider: "anthropic", model: "claude-opus-5-5", baseURL: "process://x"),
                .init(provider: "openrouter", model: "gpt-6"),
            ])
        #expect(client.methods == ["PUT /api/config"])
        #expect(client.lastHTTPBody?["profile"] as? String == "quill")
        let config = try #require(client.lastHTTPBody?["config"] as? [String: Any])
        let chain = try #require(config["fallback_providers"] as? [[String: Any]])
        #expect(chain.map { $0["model"] as? String } == ["claude-opus-5-5", "gpt-6"])
        #expect(chain[0]["base_url"] as? String == "process://x")
        #expect((config["fallback_model"] as? [String: String])?["provider"] == "")
    }

    @Test func parsesAndSortsSafeBotRoster() async {
        let client = BotFixtureClient(result: [
            "profiles": [
                [
                    "id": "research", "name": "Research", "title": "Researcher", "is_active": true,
                    "chat": ["session_id": "chat-research"],
                ],
                ["id": "default", "name": "Default", "model": "gpt-5", "is_active": false],
            ]
        ])
        let inventory = await BotService(client: client).list()
        #expect(inventory.availability == .ready)
        #expect(inventory.bots.map(\.id) == ["default", "research"])
        #expect(inventory.bots[1].chat?.sessionID == "chat-research")
    }

    @Test func parsesHermesProfileListShapeAndCanonicalSession() async {
        let client = BotFixtureClient(result: [
            "profiles": [
                [
                    "name": "research", "path": "/Users/private/.hermes/profiles/research",
                    "display_name": "Research Buddy", "description": "Find papers",
                    "model": "gpt-5", "provider": "openai", "is_default": false,
                    "skill_count": 3, "canonical_session": ["id": "root", "resolved_id": "tip", "title": "Bot Chat"],
                    "last_session": ["id": "last", "title": "Scratch", "preview": "older preview"],
                    "worker_session": ["id": "worker", "source": "kanban"],
                    "ui_meta": ["hermes-bots": ["title": "Paper Finder"]],
                    "ui_meta_revisions": ["hermes-bots": 2], "has_avatar": true,
                ]
            ], "bot_mode_protocol": true,
        ])
        let inventory = await BotService(client: client).list()
        #expect(inventory.availability == .ready)
        #expect(inventory.bots.first?.id == "research")
        #expect(inventory.bots.first?.name == "Research Buddy")
        #expect(inventory.bots.first?.chat?.sessionID == "tip")
        #expect(inventory.bots.first?.recentSession?.sessionID == "last")
        #expect(inventory.bots.first?.title == "Paper Finder")
        #expect(inventory.bots.first?.provider == "openai")
        #expect(inventory.bots.first?.model == "gpt-5")
        // A worker session without a heartbeat is historical metadata, not
        // proof that the Bot is currently working.
        #expect(inventory.bots.first?.isActive == false)
        #expect(inventory.bots.first?.preview == "older preview")
    }

    @Test func acceptsNullCanonicalSessionForNewProfile() async {
        let client = BotFixtureClient(result: [
            "profiles": [
                [
                    "name": "default",
                    "display_name": "",
                    "model": "gpt-5.6-luna",
                    "canonical_session": NSNull(),
                    "last_session": NSNull(),
                    "worker_session": NSNull(),
                ]
            ]
        ])
        let inventory = await BotService(client: client).list()
        #expect(inventory.availability == .ready)
        #expect(inventory.bots.count == 1)
        #expect(inventory.bots.first?.chat == nil)
    }

    @Test func ignoresUnknownRosterKeysWithoutStoringPath() async {
        let client = BotFixtureClient(result: [
            "profiles": [
                [
                    "name": "research",
                    "path": "/Users/private/.hermes/profiles/research",
                    "future_field": ["anything": true],
                ]
            ]
        ])
        let inventory = await BotService(client: client).list()
        #expect(inventory.availability == .ready)
        #expect(inventory.bots.map(\.id) == ["research"])
    }

    @Test func malformedIdentityOrChatFailsClosed() async {
        let noIdentity = BotFixtureClient(result: ["profiles": [["description": "no identity"]]])
        #expect(await BotService(client: noIdentity).list().availability == .malformed)

        let badChat = BotFixtureClient(result: [
            "profiles": [["name": "research", "canonical_session": ["session_id": ""]]]
        ])
        #expect(await BotService(client: badChat).list().availability == .malformed)
    }

    @Test func avatarDegradesInsteadOfFailingRoster() async {
        let client = BotFixtureClient(result: [
            "profiles": [
                ["name": "remote", "avatar_url": "https://example.com/a.png"],
                ["name": "local", "avatar_url": "data:image/png;base64,AAAA"],
                ["name": "broken", "avatar_url": "ftp://example.com/a.png"],
            ]
        ])
        let inventory = await BotService(client: client).list()
        #expect(inventory.availability == .ready)
        #expect(inventory.bots.first { $0.id == "remote" }?.avatarURL?.scheme == "https")
        #expect(inventory.bots.first { $0.id == "local" }?.avatarURL?.scheme == "data")
        #expect(inventory.bots.first { $0.id == "broken" }?.avatarURL == nil)
    }

    @Test func rosterRefreshDoesNotGenerateOrPersistMissingAvatars() async {
        let client = BotFixtureClient(result: [
            "profiles": [
                [
                    "name": "research", "is_default": false, "has_avatar": false,
                ]
            ]
        ])
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)

        await model.refreshNow()

        #expect(client.methods == ["plugins.manage", "profiles.list", "session.active_list"])
        #expect(!client.methods.contains("image.generate"))
        #expect(!client.methods.contains("profiles.set_asset"))
    }

    @Test func inventoryReplacementsBumpRosterRevision() async {
        let client = BotFixtureClient(result: ["profiles": [["name": "research", "has_avatar": false]]])
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)

        let before = model.rosterRevision
        await model.refreshNow()
        let afterFirst = model.rosterRevision
        #expect(afterFirst > before)

        await model.refreshNow()
        #expect(model.rosterRevision == afterFirst, "An unchanged roster should not invalidate transcript rows")
        let changedClient = BotFixtureClient(result: [
            "profiles": [["name": "research", "has_avatar": false], ["name": "coding", "has_avatar": false]]
        ])
        model.bind(to: changedClient, capabilityAvailable: true)
        await model.refreshNow()
        #expect(model.rosterRevision > afterFirst)
    }

    @Test func backgroundBotActivityUpdatesStatusWithoutPublishingTheWorkspaceModel() async {
        let client = BotFixtureClient(result: [
            "profiles": [["name": "research"], ["name": "coding"]]
        ])
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        await model.refreshNow()

        var workspaceUpdates = 0
        var statusUpdates: [BotActivityStatus] = []
        let workspace = model.objectWillChange.sink { workspaceUpdates += 1 }
        let status = model.activityPresentation.changes.sink { statusUpdates.append($0.status(of: "research")) }
        await confirmation("A status-reading view updates once") { changed in
            withObservationTracking {
                #expect(model.activity.status(of: "research") == .idle)
            } onChange: {
                changed()
            }

            let background = BotSessionSignal(id: "background", profileID: "research", isWorking: true)
            model.updateActivitySession(background)
            model.updateActivitySession(background)
            model.updateActivitySession(.init(id: "second-background", profileID: "research", isWorking: true))
        }
        #expect(model.activity.working == ["research"])
        model.updateActivitySession(.init(id: "background", profileID: "research", hasUnreadUpdate: true))
        model.updateActivitySession(.init(id: "second-background", profileID: "research"))
        #expect(model.activity.finished == ["research"])
        #expect(statusUpdates == [.idle, .working, .finished])
        #expect(workspaceUpdates == 0)
        withExtendedLifetime((workspace, status)) {}
    }

    @Test func liveSessionOnlyPollUpdatesBadgesWithoutRepublishingTheRoster() async {
        let client = BotFixtureClient(result: [
            "profiles": [["name": "research"], ["name": "coding"]],
            "sessions": [["session_key": "background", "status": "working"]],
        ])
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        model.updateActivitySession(.init(id: "background", profileID: "research"))
        await model.refreshNow()
        let initialRevision = model.rosterRevision
        #expect(model.activity.status(of: "research") == .working)

        var workspaceUpdates = 0
        var statuses: [BotActivityStatus] = []
        let workspace = model.objectWillChange.sink { workspaceUpdates += 1 }
        let activity = model.activityPresentation.changes.sink { statuses.append($0.status(of: "research")) }
        client.result["sessions"] = [["session_key": "background", "status": "waiting"]]
        await model.refreshNow()
        #expect(model.activityPresentation.banner.map(\.status) == [.needsInput])
        client.result["sessions"] = [] as [[String: String]]
        await model.refreshNow()
        #expect(model.activityPresentation.banner.isEmpty)

        #expect(statuses == [.working, .blocked, .idle])
        #expect(model.rosterRevision == initialRevision)
        #expect(workspaceUpdates == 0)
        withExtendedLifetime((workspace, activity)) {}
    }

    @Test func bannerReusesScopedPromptStatusAndClearsAnsweredRequests() async {
        let client = BotFixtureClient(result: [
            "profiles": [["name": "research"], ["name": "coding"]],
            "sessions": [["session_key": "question", "status": "waiting"]],
        ])
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        await model.refreshNow()

        let question = ProfileScopedID(profileID: "research", resourceID: "question")
        let approval = ProfileScopedID(profileID: "research", resourceID: "review")
        let peer = ProfileScopedID(profileID: "coding", resourceID: "question")
        let unknown = ProfileScopedID(profileID: "missing", resourceID: "question")
        let prompts: [ProfileScopedID: SidebarSessionStatus] = [
            question: .needsClarification, approval: .needsApproval, peer: .needsClarification, unknown: .needsApproval,
        ]
        let signals = BotActivitySignals(sessions: [.init(id: "question", profileID: "research")])
        model.updateActivitySignals(signals, prompts: prompts)
        let events = model.activityPresentation.banner
        #expect(events.count == 2)
        #expect(events.first { $0.botID == "research" }?.status.activityState == .approval)
        #expect(events.first { $0.botID == "coding" }?.status.activityState == .clarification)
        model.updateActivitySignals(signals, prompts: prompts)
        #expect(model.activityPresentation.banner == events)

        model.updateActivitySignals(signals, prompts: [question: .needsClarification])
        #expect(model.activityPresentation.banner.map(\.botID) == ["research"])
        #expect(model.activityPresentation.banner.map(\.status) == [.needsClarification])
        model.updateActivitySignals(signals)
        #expect(model.activity.status(of: "research") == .blocked)
        #expect(model.activityPresentation.banner.isEmpty)
    }

    @Test func createParsesHermesCreateResultWithoutTitleParam() async throws {
        let client = BotFixtureClient(result: [
            "ok": true, "name": "writer", "path": "/private", "mirrored": ["env": true],
        ])
        let details = try await BotService(client: client).create(name: "writer", title: nil, description: nil)
        #expect(client.methods == ["profiles.create"])
        #expect(client.paramsList.first?["name"] as? String == "writer")
        #expect(client.paramsList.first?["title"] == nil)
        #expect(details.id == "writer")
        #expect(details.title == nil)
    }

    @Test func createPersistsRosterTitleThroughConfigure() async throws {
        let client = CreationMetadataClient()
        let details = try await BotService(client: client).create(name: "writer", title: "Writer", description: "Words")
        #expect(client.methods == ["profiles.create", "profiles.list", "profiles.configure", "profiles.list"])
        #expect(client.createParams?["description"] as? String == "Words")
        let configureParams = client.configureParams
        #expect(configureParams?["name"] as? String == "writer")
        let uiMeta = configureParams?["ui_meta"] as? [String: Any]
        let botsMeta = uiMeta?["hermes-bots"] as? [String: Any]
        #expect(botsMeta?["title"] as? String == "Writer")
        #expect(details.title == "Writer")
    }

    @Test func createPreservesExistingMetadata() async throws {
        let client = CreationMetadataClient()
        _ = try await BotService(client: client).create(name: "writer", title: "Writer", description: nil)
        #expect(client.meta["title"] as? String == "Writer")
        #expect(client.meta["sectionId"] as? String == "team")
    }

    @Test func createReportsPartialWhenTitlePersistenceFails() async throws {
        let client = BotFailingConfigureClient(createResult: ["ok": true, "name": "writer"])
        do {
            _ = try await BotService(client: client).create(name: "writer", title: "Writer", description: nil)
            Issue.record("Expected a partial creation outcome")
        } catch let partial as BotCreationPartialError {
            #expect(partial.profileID == "writer")
        }
    }

    @Test func creationDoesNotClaimRoleWhenReadbackDisagrees() async {
        let client = CreationMetadataClient()
        client.ignoreMetadataWrite = true
        do {
            _ = try await BotService(client: client).create(name: "writer", title: "Writer", description: nil)
            Issue.record("Expected an unconfirmed role")
        } catch let partial as BotCreationPartialError {
            #expect(partial.profileID == "writer")
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func draftRetriesRoleWithoutCreatingAnotherProfile() async {
        let client = CreationMetadataClient()
        client.failConfigureOnce = true
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        await model.refreshNow(force: true)
        let draft = BotCreationDraft()
        draft.name = "writer"
        draft.role = "Writer"
        await draft.create(model)
        #expect(model.partialCreatedBotID == "writer")
        await draft.create(model)
        #expect(client.methods.filter { $0 == "profiles.create" }.count == 1)
        #expect(draft.finished?.id == "writer")
    }

    @Test func draftDoesNotRecreateWhenRosterReadbackIsMissing() async {
        let client = CreationMetadataClient()
        client.hideCreatedRoster = true
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        await model.refreshNow(force: true)
        let draft = BotCreationDraft()
        draft.name = "writer"
        await draft.create(model)
        await draft.create(model)
        #expect(client.methods.filter { $0 == "profiles.create" }.count == 1)
        #expect(draft.finished == nil)
    }

    @Test func draftDoesNotRecreateAfterUnknownAdmission() async {
        let client = CreationMetadataClient()
        client.failCreateAfterAdmission = true
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        await model.refreshNow(force: true)
        let draft = BotCreationDraft()
        draft.name = "writer"
        await draft.create(model)
        await draft.create(model)
        #expect(client.methods.filter { $0 == "profiles.create" }.count == 1)
        #expect(model.botCreationError?.contains("could not be confirmed") == true)
    }

    @Test func createFailsClosedWhenHermesRejects() async {
        let client = BotFixtureClient(result: ["ok": false, "name": "writer"])
        do {
            _ = try await BotService(client: client).create(name: "writer", title: nil, description: nil)
            Issue.record("expected rejection")
        } catch {}
    }

    @Test func describeParsesConfigurationSnapshotShape() async throws {
        let client = BotFixtureClient(result: [
            "name": "research", "description": "Find papers",
            "soul": "raw instructions", "model": ["provider": "openai", "default": "gpt-5"],
            "skills": [["name": "search", "enabled": true]], "toolsets": [], "mcp_servers": [],
        ])
        let details = try await BotService(client: client).describe(profileID: "research")
        #expect(client.lastParams?["name"] as? String == "research")
        #expect(details.id == "research")
        #expect(details.model == "gpt-5")
        #expect(details.description == "Find papers")
    }

    @Test func configureAddressesProfileByNameAndRejectsSensitiveFields() async {
        let rejected = BotFixtureClient(result: [:])
        do {
            _ = try await BotService(client: rejected).configure(profileID: "writer", fields: ["token": "secret"])
            Issue.record("expected rejection")
        } catch { #expect(rejected.lastMethod == nil) }

        let client = BotFixtureClient(result: [:])
        client.stubNextResult = [
            "name": "writer", "description": "Words", "model": ["provider": "openai", "default": "gpt-5"], "skills": [],
            "toolsets": [], "mcp_servers": [],
        ]
        _ = try? await BotService(client: client).configure(profileID: "writer", fields: ["description": "Words"])
        #expect(client.methods.first == "profiles.configure")
        #expect(client.paramsList.first?["name"] as? String == "writer")
        #expect(client.paramsList.first?["profile"] == nil)
    }

    @Test func unavailableRosterSurfacesTransportReason() async {
        let client = BotErroringClient(message: "Hermes did not respond in time.")
        let inventory = await BotService(client: client).list()
        #expect(inventory.availability == .unavailable)
        #expect(inventory.diagnostic.contains("did not respond in time"))
    }

    @Test func unknownMethodErrorClassifiesUnsupported() async {
        let client = BotErroringClient(message: "unknown method: profiles.list")
        let inventory = await BotService(client: client).list()
        #expect(inventory.availability == .unsupported)
    }

    @Test func rosterReadsBotModeMetaAndPresence() async {
        let now = Date().timeIntervalSince1970
        let client = BotFixtureClient(result: [
            "profiles": [
                [
                    "name": "research",
                    "canonical_session": NSNull(),
                    "ui_meta": [
                        "hermes-bots": [
                            "title": "Paper Finder", "hidden": true, "sectionId": "sec-1", "sectionName": " Clients ",
                        ]
                    ],
                    "has_avatar": true, "is_default": false,
                    "worker_session": ["id": "w1", "last_active": now - 10],
                ]
            ]
        ])
        let inventory = await BotService(client: client).list()
        #expect(inventory.availability == .ready)
        let bot = inventory.bots.first
        #expect(bot?.title == "Paper Finder")
        #expect(bot?.isHidden == true)
        #expect(bot?.hasAvatar == true)
        #expect(bot?.isRecentlyActive == true)
        #expect(bot?.isWorkingNow == true)
        #expect(bot?.worker?.sessionID == "w1")
        #expect(bot?.sectionID == "sec-1")
        #expect(bot?.sectionName == "Clients")
    }

    @Test func staleWorkerSessionDoesNotKeepBotWorkingForever() async throws {
        let client = BotFixtureClient(result: [
            "profiles": [
                [
                    "name": "rook",
                    "worker_session": [
                        "id": "worker-old", "source": "kanban", "last_active": Date().timeIntervalSince1970 - 360,
                    ],
                ]
            ]
        ])
        let inventory = await BotService(client: client).list()
        let bot = try #require(inventory.bots.first)
        #expect(bot.isActive == false)
        #expect(bot.isWorkingNow == false)
    }

    @Test func avatarAssetRoundTripUsesAssetRPCs() async throws {
        let imageData = Data([0x89, 0x50, 0x4E, 0x47])
        let dataURL = "data:image/png;base64,\(imageData.base64EncodedString())"
        let client = BotFixtureClient(result: [:])
        client.stubNextResult = ["found": true, "data": dataURL]
        let service = BotService(client: client)
        let fetched = await service.avatarImageData(profileID: "research")
        #expect(fetched == imageData)
        #expect(client.methods.first == "profiles.get_asset")

        try await service.setAvatar(profileID: "research", dataURL: dataURL)
        #expect(client.methods.last == "profiles.set_asset")
        #expect(client.paramsList.last?["data"] as? String == dataURL)
    }

    @Test func rosterMetaWriteSendsCompleteBotModeBlock() async throws {
        let client = BotFixtureClient(result: ["profiles": [["name": "research"]]])
        _ = try await BotService(client: client).setRosterMeta(
            profileID: "research", title: "Paper Finder", hidden: false)
        let params = client.paramsList.last
        #expect(params?["name"] as? String == "research")
        let meta = (params?["ui_meta"] as? [String: Any])?["hermes-bots"] as? [String: Any]
        #expect(meta?["title"] as? String == "Paper Finder")
        #expect(meta?["hidden"] as? Bool == false)
    }

    @Test func rosterMetadataPreservesOtherClientsFieldsAndUsesRevision() async throws {
        let client = MetadataFixtureClient()
        try await BotService(client: client).setRosterMeta(profileID: "research", title: nil, hidden: true)
        let params = try #require(client.configured)
        let meta = try #require((params["ui_meta"] as? [String: Any])?["hermes-bots"] as? [String: Any])
        #expect(meta["title"] as? String == "Research")
        #expect(meta["sectionId"] as? String == "team")
        #expect(meta["sectionName"] as? String == "Team")
        #expect(meta["hidden"] as? Bool == true)
        #expect((params["ui_meta_expected_revisions"] as? [String: Int])?["hermes-bots"] == 4)
    }

    @Test func rosterSectionWriteKeepsOtherFieldsAndClears() async throws {
        let client = MetadataFixtureClient()
        try await BotService(client: client).setRosterSection(profileID: "research", id: "sec-2", name: "Clients")
        var meta = try #require(
            ((client.configured?["ui_meta"] as? [String: Any])?["hermes-bots"]) as? [String: Any])
        #expect(meta["sectionId"] as? String == "sec-2")
        #expect(meta["sectionName"] as? String == "Clients")
        #expect(meta["title"] as? String == "Research")

        try await BotService(client: client).setRosterSection(profileID: "research", id: nil, name: nil)
        meta = try #require(((client.configured?["ui_meta"] as? [String: Any])?["hermes-bots"]) as? [String: Any])
        #expect(meta["sectionId"] == nil && meta["sectionName"] == nil)
        #expect(meta["title"] as? String == "Research")
    }

    @Test func displayNameRoundTripsWithoutRenamingProfileID() async throws {
        let client = MetadataFixtureClient()
        let service = BotService(client: client)
        try await service.setAndConfirmRosterTitle(profileID: "research", title: "Research", displayName: "R&D")
        let renamedRoster = await service.rosterList()
        let renamed = try #require(renamedRoster.bots.first)
        #expect(renamed.id == "research")
        #expect(renamed.name == "R&D")
        #expect(renamed.faceSeed == "R&D")
        #expect(renamed.sectionID == "team")
        try await service.setAndConfirmRosterTitle(profileID: "research", title: "Research", displayName: "")
        let restored = await service.rosterList()
        #expect(restored.bots.first?.name == "research")
        #expect(restored.bots.first?.faceSeed == "research")
    }

    @Test func faceAccessoryRoundTripsWithoutChangingOtherRosterMetadata() async throws {
        let client = MetadataFixtureClient()
        let service = BotService(client: client)
        try await service.setAndConfirmRosterTitle(profileID: "research", title: "Research", faceAccessory: .beret)
        var roster = await service.rosterList()
        #expect(roster.bots.first?.faceAccessory == .beret)
        #expect(roster.bots.first?.liveFaceAccessory == .beret)
        #expect(roster.bots.first?.sectionID == "team")
        #expect((client.configured?["ui_meta_expected_revisions"] as? [String: Int])?["hermes-bots"] == 4)

        try await service.setAndConfirmRosterTitle(
            profileID: "research", title: "Research", faceAccessory: HermFaceAccessory.none)
        roster = await service.rosterList()
        #expect(roster.bots.first?.faceAccessory == HermFaceAccessory.none)
        #expect(roster.bots.first?.liveFaceAccessory == HermFaceAccessory.none)
        #expect(roster.bots.first?.sectionName == "Team")
    }

    @Test func concurrentMetadataWritesPreserveBothChanges() async throws {
        let client = ConcurrentMetadataClient()
        let service = BotService(client: client)
        let first = Task { try await service.setRosterMeta(profileID: "research", title: "New", hidden: nil) }
        for await _ in client.firstWriteStarted { break }
        let (started, signal) = AsyncStream<Void>.makeStream()
        let second = Task {
            signal.yield(())
            try await service.setRosterMeta(profileID: "research", title: nil, hidden: true)
        }
        for await _ in started { break }
        client.releaseFirst.yield(())
        client.releaseFirst.finish()
        try await first.value
        try await second.value
        #expect(client.meta["title"] as? String == "New")
        #expect(client.meta["hidden"] as? Bool == true)
    }

    @Test func profileEditReportsFailureWhenRoleCannotBeSaved() async {
        let client = BotFixtureClient(result: ["ok": true])
        do {
            _ = try await BotService(client: client).applyProfileEdit(
                profileID: "research", title: "New", description: "D", soul: "S", provider: nil, model: nil,
                disabledSkills: [], enabledToolsets: nil, enabledMCPServers: [], confirmExpensiveModel: false)
            Issue.record("Expected a role persistence failure")
        } catch {}
    }

    @Test func profileEditSurfacesGuardedModelConfirmation() async throws {
        let client = BotFixtureClient(result: [:])
        client.stubNextResult = [
            "ok": false, "applied": ["model": false], "confirm_required": true, "confirm_message": "Expensive model",
        ]
        let outcome = try await BotService(client: client).applyProfileEdit(
            profileID: "research", title: "T", description: "D", soul: "S",
            provider: "openai", model: "gpt-expensive",
            disabledSkills: [], enabledToolsets: nil, enabledMCPServers: [], confirmExpensiveModel: false
        )
        #expect(outcome == .needsConfirmation("Expensive model"))
    }

    @Test func modelProfileEditFailureIsNotAConfirmation() async {
        let model = BotModeModel()
        model.bind(to: BotErroringClient(message: "Hermes did not respond in time."), capabilityAvailable: true)
        let detail = BotProfileDetail(
            id: "research", title: "T", description: "D", soul: "S",
            provider: nil, model: nil, skills: [], toolsets: [],
            toolsetsPinned: false, mcpServers: []
        )

        let result = await model.applyProfileEdit(detail, confirmExpensiveModel: false)

        guard case .failed(let message) = result else {
            Issue.record("expected a failure, not \(result)")
            return
        }
        #expect(message.contains("did not respond in time"))
    }

    @Test func modelProfileEditRelayGuardedModelConfirmation() async {
        let client = BotFixtureClient(result: [:])
        client.stubNextResult = ["confirm_required": true, "confirm_message": "Expensive model"]
        let model = BotModeModel()
        model.bind(to: client, capabilityAvailable: true)
        let detail = BotProfileDetail(
            id: "research", title: "T", description: "D", soul: "S",
            provider: "openai", model: "gpt-expensive", skills: [], toolsets: [],
            toolsetsPinned: false, mcpServers: []
        )

        let result = await model.applyProfileEdit(detail, confirmExpensiveModel: false)

        #expect(result == .needsConfirmation("Expensive model"))
    }

    @Test func encodeDataURLLabelsImageTypesByMagicBytes() {
        #expect(
            BotService.encodeDataURL(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A]))?.hasPrefix("data:image/png;base64,")
                == true)
        #expect(BotService.encodeDataURL(Data([0xFF, 0xD8, 0xFF, 0xE0]))?.hasPrefix("data:image/jpeg;base64,") == true)
        #expect(BotService.encodeDataURL(Data("RIFF1234WEBPVP8 ".utf8))?.hasPrefix("data:image/webp;base64,") == true)
        #expect(BotService.encodeDataURL(Data("not an image".utf8)) == nil)
    }

    @Test func duplicateReportsPartialWhenRoleCannotBeSaved() async {
        let client = CreationMetadataClient()
        client.failConfigureOnce = true
        do {
            try await BotService(client: client).duplicate(profileID: "original", newName: "writer", title: "Writer")
            Issue.record("Expected partial duplication")
        } catch let partial as BotCreationPartialError {
            #expect(partial.profileID == "writer")
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func duplicateSendsCloneFrom() async throws {
        let client = BotFixtureClient(result: ["ok": true, "name": "research-2"])
        _ = try await BotService(client: client).duplicate(profileID: "research", newName: "research-2", title: nil)
        #expect(client.methods.first == "profiles.create")
        #expect(client.paramsList.first?["clone_from"] as? String == "research")
    }

    @Test func createPassesCloneAndNoSkillsOptions() async throws {
        let client = BotFixtureClient(result: ["ok": true, "name": "writer"])
        _ = try await BotService(client: client).create(
            name: "writer", title: nil, description: nil, cloneFrom: "research", skipsSkills: true)
        #expect(client.paramsList.first?["clone_from"] as? String == "research")
        #expect(client.paramsList.first?["no_skills"] as? Bool == true)
    }

    @Test func routineParsingAndNamespacing() {
        let jobName = "[bot:research] Summarize inbox"
        let routine = BotService.parseRoutine(["name": jobName, "schedule": "every day 9am", "prompt": "Summarize."])
        #expect(routine?.profileID == "research")
        #expect(routine?.name == "Summarize inbox")
        #expect(routine?.jobName == jobName)
        #expect(routine?.schedule == "every day 9am")

        #expect(BotService.parseRoutine(["name": "plain cron job", "schedule": "every day 9am"]) == nil)
        #expect(BotService.routineJobName(profileID: "research", title: "Digest") == "[bot:research] Digest")
        #expect(BotService.isSafeSchedule("every monday 9am"))
        #expect(!BotService.isSafeSchedule("  "))
    }

    @Test func routinesListFiltersThroughCronManage() async {
        let client = BotFixtureClient(result: [
            "jobs": [
                ["name": "[bot:research] Digest", "schedule": "every day 9am", "prompt": "Digest."],
                ["name": "system backup", "schedule": "every day 5am"],
            ]
        ])
        let routines = await BotService(client: client).listRoutines()
        #expect(routines.count == 1)
        #expect(routines.first?.profileID == "research")
    }

    @Test func forceRefreshVerifiesContractDespiteCapabilityFlag() async {
        let model = BotModeModel()
        model.setCapabilityAvailable(false)
        model.bind(to: BotFixtureClient(result: ["profiles": [["name": "research"]]]), capabilityAvailable: false)
        #expect(!model.canCreateBots)
        await model.refreshNow(force: true)
        #expect(model.inventory.availability == .ready)
        #expect(model.canCreateBots)
    }

    @Test func gatedRefreshSkipsWhenCapabilityFlagIsFalse() async {
        let model = BotModeModel()
        let client = BotFixtureClient(result: ["profiles": [["name": "research"]]])
        model.bind(to: client, capabilityAvailable: false)
        model.setCapabilityAvailable(false)
        await model.refreshNow()
        #expect(model.inventory.availability == .unsupported)
        #expect(client.methods.isEmpty)
    }

    @Test func staleCapabilitySnapshotDoesNotClobberReadyRoster() async {
        let model = BotModeModel()
        model.bind(to: BotFixtureClient(result: ["profiles": [["name": "research"]]]), capabilityAvailable: true)
        await model.refreshNow()
        #expect(model.inventory.availability == .ready)
        model.setCapabilityAvailable(false)
        #expect(model.inventory.availability == .ready)
        #expect(model.inventory.bots.map(\.id) == ["research"])
    }

    @Test func canonicalBotChatTitleMatchesHermesContract() {
        #expect(BotService.canonicalBotChatTitle == "Bot Chat")
    }

    @Test func rosterPresentationPrioritizesRoleAndHonestActivity() {
        let bot = BotSummary(
            id: "zephyr",
            name: "Zephyr",
            title: "Security Reviewer",
            description: "Security review specialist",
            model: "gpt-5.6-terra",
            isActive: true,
            chat: nil,
            avatarURL: nil,
            preview: "Reviewed authentication boundary",
            lastActive: nil,
            isHidden: false,
            hasAvatar: false,
            isDefault: false
        )

        #expect(BotRosterPresentation.role(for: bot) == "Security Reviewer")
        #expect(
            BotRosterPresentation.railTooltip(for: bot)
                == "Zephyr\nSecurity Reviewer\n\nSecurity review specialist")
    }

    @Test func futureLastActiveTimestampIsNotRecentlyActive() {
        let futureBot = BotSummary(
            id: "clock-skew",
            name: "Clock skew",
            title: nil,
            description: nil,
            model: nil,
            isActive: false,
            chat: nil,
            avatarURL: nil,
            preview: nil,
            lastActive: Date().addingTimeInterval(60),
            isHidden: false,
            hasAvatar: false,
            isDefault: false
        )

        #expect(!futureBot.isRecentlyActive)
    }

    @Test func savedGlossyHermFacesAreRecognized() throws {
        let renderer = ImageRenderer(
            content: Canvas { context, _ in
                BotFaceMark.draw(
                    in: &context, id: "pilot", size: 160, mood: .idle, pose: .rest, theme: .glass,
                    legacyIdentityHue: true, design: .classic)
            }.frame(width: 160, height: 160))
        renderer.scale = 1
        let tiff = try #require(renderer.nsImage?.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        #expect(BotAvatarView.showsHermFace(png, id: "pilot"))
        #expect(!BotAvatarView.showsHermFace(png, id: "zephyr"))
    }

    /// Saved Herm faces are drawn live; another Bot's face or other art stays an image.
    @MainActor @Test func previousGlossyPaletteStillRecognizesSavedFaces() throws {
        let image = try #require(
            BotFaceMark.still(id: "pilot", theme: .glass, originalColors: true, design: .classic).nsImage)
        let tiff = try #require(image.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: tiff))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(BotAvatarView.matchesHermFace(png, id: "pilot"))
        #expect(!BotAvatarView.matchesHermFace(png, id: "zephyr"))
    }

    @MainActor @Test func savedHermFaceIsRecognizedOnlyForItsOwnBot() throws {
        let png = try #require(BotFaceMark.png(id: "pilot"))
        #expect(BotAvatarView.matchesHermFace(png, id: "pilot"))
        #expect(!BotAvatarView.matchesHermFace(png, id: "zephyr"))
        // Blob faces saved before Herm Faces still count as Herm faces.
        let tiff = try #require(BotFaceMark.still(id: "pilot", legacy: true).nsImage?.tiffRepresentation)
        let legacy = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        #expect(BotAvatarView.matchesHermFace(legacy, id: "pilot"))
        #expect(!BotAvatarView.matchesHermFace(legacy, id: "zephyr"))
        #expect(!BotAvatarView.matchesHermFace(Data("not an image".utf8), id: "pilot"))
    }

    @MainActor @Test(arguments: [HermFaceGenes.Design.classic, .geometric])
    func earlierMatteHermFaceStillDrawsLive(design: HermFaceGenes.Design) throws {
        let tiff = try #require(BotFaceMark.still(id: "pilot", design: design).nsImage?.tiffRepresentation)
        let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
        #expect(BotAvatarView.showsHermFace(png, id: "pilot"))
        #expect(!BotAvatarView.showsHermFace(png, id: "zephyr"))
    }

    @Test(arguments: HermFaceAccessory.allCases)
    func savedAccessoriesStillAllowLiveRedrawing(accessory: HermFaceAccessory) throws {
        let png = try #require(BotFaceMark.png(id: "pilot", accessory: accessory))
        if accessory != .none { #expect(png != BotFaceMark.png(id: "pilot")) }
        #expect(BotAvatarView.matchesHermFace(png, id: "pilot"))
        #expect(!BotAvatarView.matchesHermFace(png, id: "zephyr"))
    }

    @Test(arguments: BotAppearance.allCases, [HermFaceAccessory.none, .roundGlasses])
    func savedFacesInEveryAppearanceStillAllowLiveRedrawing(
        appearance: BotAppearance, accessory: HermFaceAccessory
    ) throws {
        let png = try #require(BotFaceMark.png(id: "pilot", accessory: accessory, appearance: appearance))
        #expect(BotAvatarView.matchesHermFace(png, id: "pilot"))
        #expect(!BotAvatarView.matchesHermFace(png, id: "zephyr"))
    }

    @Test(arguments: [true, false])
    func savedRoundedFacesWithAccessoriesStillAnimateAfterARedesign(changedBody: Bool) throws {
        let id = try #require(
            (0..<80).map { "bot-\($0)" }.first {
                (HermFaceGenes(id: $0).body != HermFaceGenes(id: $0, design: .rounded).body) == changedBody
            })
        let tiff = try #require(
            BotFaceMark.still(id: id, design: .rounded, accessory: .scarf).nsImage?.tiffRepresentation)
        let image = try #require(NSBitmapImageRep(data: tiff))
        let png = try #require(image.representation(using: .png, properties: [:]))
        #expect(BotAvatarView.matchesHermFace(png, id: id))
    }
}

@MainActor
private final class CreationMetadataClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var meta: [String: Any] = ["sectionId": "team"]
    var failConfigureOnce = false
    var hideCreatedRoster = false
    var failCreateAfterAdmission = false
    var ignoreMetadataWrite = false
    private var created = false
    private(set) var methods: [String] = []
    private(set) var createParams: [String: Any]?
    private(set) var configureParams: [String: Any]?
    func connect() async throws {}
    func close() {}
    func fetchHTTP(_ path: String) async throws -> [String: Any] { [:] }
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        methods.append(method)
        switch method {
        case "profiles.create":
            createParams = params
            created = true
            if failCreateAfterAdmission { throw URLError(.timedOut) }
            return ["ok": true, "name": "writer"]
        case "profiles.list":
            return [
                "profiles": created && !hideCreatedRoster ? [["name": "writer", "ui_meta": ["hermes-bots": meta]]] : []
            ]
        case "profiles.configure":
            configureParams = params
            if failConfigureOnce {
                failConfigureOnce = false
                throw URLError(.timedOut)
            }
            if !ignoreMetadataWrite {
                meta = (params["ui_meta"] as? [String: Any])?["hermes-bots"] as? [String: Any] ?? [:]
            }
            return ["ok": true]
        default: return [:]
        }
    }
}

@MainActor
private final class ConcurrentMetadataClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    private let firstWrite = AsyncStream<Void>.makeStream()
    private let firstStarted = AsyncStream<Void>.makeStream()
    var firstWriteStarted: AsyncStream<Void> { firstStarted.stream }
    var releaseFirst: AsyncStream<Void>.Continuation { firstWrite.continuation }
    var meta: [String: Any] = ["title": "Old", "hidden": false]
    private var writes = 0
    func connect() async throws {}
    func close() {}
    func fetchHTTP(_ path: String) async throws -> [String: Any] { [:] }
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        if method == "profiles.list" {
            return ["profiles": [["name": "research", "ui_meta": ["hermes-bots": meta]]]]
        }
        if method == "profiles.configure" {
            writes += 1
            let update = (params["ui_meta"] as? [String: Any])?["hermes-bots"] as? [String: Any] ?? [:]
            if writes == 1 {
                firstStarted.continuation.yield(())
                for await _ in firstWrite.stream { break }
            }
            meta = update
            return ["ok": true]
        }
        return [:]
    }
}

@MainActor
private final class MetadataFixtureClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    private(set) var configured: [String: Any]?
    func connect() async throws {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        if method == "profiles.list" {
            return [
                "profiles": [
                    [
                        "name": "research",
                        "ui_meta": configured?["ui_meta"] ?? [
                            "hermes-bots": [
                                "title": "Research", "sectionId": "team", "sectionName": "Team", "hidden": false,
                            ]
                        ], "ui_meta_revisions": ["hermes-bots": 4],
                    ]
                ]
            ]
        }
        if method == "profiles.configure" {
            configured = params
            return ["ok": true]
        }
        return [:]
    }
    func fetchHTTP(_ path: String) async throws -> [String: Any] { [:] }
    func close() {}
}

@MainActor
private final class BotFixtureClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var result: [String: Any]
    var stubNextResult: [String: Any]?
    var onProfileRequest: (() async -> Void)?
    var onLiveSessionsRequest: (() async -> Void)?
    var failingMethod: String?
    private(set) var lastMethod: String?
    private(set) var lastParams: [String: Any]?
    private(set) var methods: [String] = []
    private(set) var paramsList: [[String: Any]] = []
    init(result: [String: Any]) { self.result = result }
    func connect() async throws {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        methods.append(method)
        paramsList.append(params)
        lastMethod = method
        lastParams = params
        if method == "profiles.list" { await onProfileRequest?() }
        if method == "session.active_list" { await onLiveSessionsRequest?() }
        defer { stubNextResult = nil }
        if method == failingMethod { throw URLError(.timedOut) }
        return stubNextResult ?? result
    }
    func fetchHTTP(_ path: String) async throws -> [String: Any] { [:] }
    private(set) var lastHTTPBody: [String: Any]?
    func sendHTTP(_ method: String, path: String, body: [String: Any]) async throws -> [String: Any] {
        methods.append("\(method) \(path)")
        lastHTTPBody = body
        return ["ok": true]
    }
    func close() {}
}

@MainActor
private final class BotErroringClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    let message: String
    init(message: String) { self.message = message }
    func connect() async throws {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        throw NSError(domain: "Hermes", code: 408, userInfo: [NSLocalizedDescriptionKey: message])
    }
    func fetchHTTP(_ path: String) async throws -> [String: Any] { [:] }
    func close() {}
}

@MainActor
private final class BotFailingConfigureClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    let createResult: [String: Any]
    private(set) var methods: [String] = []
    init(createResult: [String: Any]) { self.createResult = createResult }
    func connect() async throws {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        methods.append(method)
        if method == "profiles.configure" { throw NSError(domain: "HermesControl", code: 5064) }
        return createResult
    }
    func fetchHTTP(_ path: String) async throws -> [String: Any] { [:] }
    func close() {}
}
