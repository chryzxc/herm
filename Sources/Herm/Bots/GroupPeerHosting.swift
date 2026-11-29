import CryptoKit
import Foundation

@MainActor
enum GroupPeerHosting {
    struct Selection: Identifiable {
        struct ID: Hashable {
            let gateway: String
            let profile: String
        }

        let source: GatewayBotListSource
        let bot: BotSummary

        var id: ID { ID(gateway: source.id, profile: bot.id) }
    }

    struct APIServerRequired: LocalizedError {
        let gatewayID: String
        let gatewayName: String
        let botName: String

        var errorDescription: String? {
            "\(botName) on \(gatewayName) can’t join through RoomLink. Enable the Hermes API server on \(gatewayName), then start or restart its messaging gateway."
        }
    }

    struct Target {
        let selection: Selection
        let installation: String
        let digest: String
        let endpoint: String
        let generation: Int
        let supportsRenewal: Bool
    }

    struct Plan {
        let installation: String
        let generation: Int
        let targets: [Target]
    }

    static var connectionChanged: GatewayConnectionError {
        .unavailable("The gateway connection changed. Check the selected bots and try again.")
    }

    static func canHost(_ caps: [String: Any]) -> Bool {
        caps["driver"] as? Bool == true && caps["persistent_process"] as? Bool == true
            && (caps["methods"] as? [String])?.contains(HermesFeatureIDs.ID.groupsPeerRegister.rawValue) == true
    }

    static func check(owner: GroupChatStore, name: String, local: [BotSummary], peers: [Selection]) async throws -> Plan
    {
        let generation = owner.bindingGeneration
        let caps = try await capabilities(owner, gateway: name)
        guard canHost(caps), let installation = caps["authority_gateway_id"] as? String, !installation.isEmpty else {
            throw GatewayConnectionError.unavailable("\(name) can’t host group chats with bots from other gateways.")
        }
        if let seatable = caps["seatable_profiles"] as? [String],
            let blocked = local.first(where: { !seatable.contains($0.id) })
        {
            throw GatewayConnectionError.unavailable("\(blocked.name) can’t join group chats on \(name).")
        }
        var targets: [Target] = []
        for selection in peers {
            let store = selection.source.bots.groupChats
            let generation = store.bindingGeneration
            let caps = try await capabilities(store, gateway: selection.source.name, profileID: selection.bot.id)
            let link = caps["room_link"] as? [String: Any]
            let canInvite =
                (caps["methods"] as? [String])?.contains(HermesFeatureIDs.ID.groupsPeerInvite.rawValue) == true
            guard canInvite, link?["enabled"] as? Bool == true else {
                let reason = canInvite ? link?["reason"] as? String : "peer_invite_unsupported"
                if reason == "api_server_required" {
                    throw APIServerRequired(
                        gatewayID: selection.source.id, gatewayName: selection.source.name, botName: selection.bot.name)
                }
                throw unavailable(selection, reason: reason)
            }
            let catalog = link?["catalog"] as? [String: Any]
            let endpoint = catalog?["endpoint"] as? [String: Any]
            let policy = catalog?["execution_policy"] as? [String: Any]
            guard let lender = caps["authority_gateway_id"] as? String, !lender.isEmpty, lender != installation,
                catalog?["installation_id"] as? String == lender,
                (catalog?["protocol_versions"] as? [Int])?.contains(2) == true,
                (catalog?["link_modes"] as? [String])?.contains("direct") == true,
                catalog?["persistent_process"] as? Bool == true, catalog?["text"] as? Bool == true,
                catalog?["attachments"] as? Bool == false, policy?["target_profile"] as? String == selection.bot.id,
                let digest = catalog?["catalog_digest"] as? String, !digest.isEmpty
            else {
                throw unavailable(selection, reason: nil)
            }
            guard endpoint?["available"] as? Bool == true, let url = endpoint?["url"] as? String, !url.isEmpty else {
                throw unavailable(selection, reason: "endpoint_required")
            }
            guard !targets.contains(where: { $0.installation == lender && $0.selection.bot.id == selection.bot.id })
            else {
                throw GatewayConnectionError.unavailable("The same bot is selected through two gateway connections.")
            }
            let supportsRenewal = (caps["features"] as? [String])?.contains("peer_renewal_horizon") == true
            targets.append(
                Target(
                    selection: selection, installation: lender, digest: digest, endpoint: url, generation: generation,
                    supportsRenewal: supportsRenewal))
        }
        guard owner.bindingGeneration == generation else { throw connectionChanged }
        return Plan(installation: installation, generation: generation, targets: targets)
    }

    static func createRoom(
        owner: GroupChatStore, ownerName: String, name: String, roomID: String, local: [BotSummary],
        peers: [Selection], manual: [RemoteMemberInvite]
    ) async throws -> GroupRoomCreationOutcome {
        guard !peers.isEmpty else { return await owner.create(name: name, bots: local, remote: manual, roomID: roomID) }
        let plan = try await check(owner: owner, name: ownerName, local: local, peers: peers)
        let invites = try await prepare(plan, roomID: roomID, local: local, manual: manual)
        guard owner.bindingGeneration == plan.generation,
            plan.targets.allSatisfy({ $0.selection.source.bots.groupChats.bindingGeneration == $0.generation })
        else { throw connectionChanged }
        try Task.checkCancellation()
        return await owner.create(name: name, bots: local, remote: invites, roomID: roomID)
    }

    private static func prepare(_ plan: Plan, roomID: String, local: [BotSummary], manual: [RemoteMemberInvite])
        async throws
        -> [RemoteMemberInvite]
    {
        var used = Set(local.map { GroupChatStore.handle(for: $0.id).lowercased() })
        used.formUnion(["all", "everyone"])
        used.formUnion(manual.map { $0.handle.lowercased() })
        var invites = manual
        for target in plan.targets {
            let selection = target.selection
            let store = selection.source.bots.groupChats
            guard store.bindingGeneration == target.generation else { throw connectionChanged }
            let handle = uniqueHandle(GroupChatStore.handle(for: selection.bot.id), used: &used)
            let identity = [roomID, target.installation, selection.bot.id].joined(separator: "\0")
            let memberID =
                "peer-"
                + SHA256.hash(data: Data(identity.utf8)).prefix(12)
                .map { String(format: "%02x", $0) }.joined()
            let request = RemoteMemberRequest(
                roomID: roomID, homeInstallID: plan.installation, memberID: memberID,
                handle: handle)
            let invite = try await store.peerInvite(
                request, bot: selection.bot, supportsRenewal: target.supportsRenewal)
            let catalog = invite.catalog
            guard invite.endpointURL == target.endpoint,
                (catalog["endpoint"] as? [String: Any])?["url"] as? String == target.endpoint,
                catalog["installation_id"] as? String == target.installation,
                catalog["catalog_digest"] as? String == target.digest
            else { throw connectionChanged }
            invites.append(invite)
        }
        return invites
    }

    private static func unavailable(_ selection: Selection, reason: String?) -> GatewayConnectionError {
        let guidance: String
        switch reason {
        case "durable_run_storage_required":
            guidance = "Enable durable run storage on that gateway, then retry."
        case "gateway_roomlink_secret_unavailable":
            guidance = "Check that Hermes on that gateway can access its RoomLink signing key, then retry."
        case "execution_policy_unsupported":
            guidance = "Check this bot’s command approval settings. RoomLink requires manual or smart approvals."
        case "endpoint_required":
            guidance =
                "Set gateway.room_link_url to an address the room’s gateway can reach, restart Hermes there, then retry."
        case "peer_invite_unsupported":
            guidance = "Update Hermes on that gateway to a version that supports RoomLink invitations."
        default:
            guidance = "Check that Hermes serves this bot with a compatible RoomLink setup."
        }
        return .unavailable(
            "\(selection.bot.name) on \(selection.source.name) can’t join through RoomLink. \(guidance)")
    }

    private static func capabilities(_ store: GroupChatStore, gateway: String, profileID: String? = nil) async throws
        -> [String: Any]
    {
        do {
            return try await store.groupCapabilities(profileID: profileID)
        } catch {
            try Task.checkCancellation()
            let detail = HermesDiagnosticsService.safeSummary(error.localizedDescription)
            throw GatewayConnectionError.unavailable("Couldn’t check RoomLink on \(gateway). \(detail)")
        }
    }

    private static func uniqueHandle(_ base: String, used: inout Set<String>) -> String {
        var handle = base
        var number = 2
        while !used.insert(handle.lowercased()).inserted {
            let suffix = "-\(number)"
            handle = String(base.prefix(64 - suffix.count)) + suffix
            number += 1
        }
        return handle
    }
}
