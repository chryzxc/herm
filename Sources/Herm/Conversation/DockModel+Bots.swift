import Foundation

extension DockModel {
    func makeBotMode() -> BotModeModel {
        let settings = gatewaySettings
        let defaults = settings.presentationDefaults
        let bots = BotModeModel(defaults: defaults, publishesGlobalMentions: secondaryGatewaySettings == nil)
        bots.routineInventoryInterval = { [weak self] in self?.syncPolicy.inventoryInterval ?? 0 }
        bots.groupChats.replyNotifier = { room, event in
            GroupReplyNotifier.post(room: room, event: event, gatewayID: settings.id)
        }
        bots.bind(to: controlRPCClient, capabilityAvailable: false)
        isBotModeLoaded = true
        syncBotActivitySignals()
        return bots
    }

    /// Feeds the Bot activity board the session state Herm tracks from
    /// gateway events, so a Bot's status flips without waiting for a poll.
    /// Coalesces inventory changes into one pass. Live status updates send
    /// the affected session's signal directly.
    func syncBotActivitySignals() {
        guard !botActivitySyncPending else { return }
        botActivitySyncPending = true
        Task { @MainActor [weak self] in self?.flushBotActivitySignals() }
    }

    func flushBotActivitySignals() {
        botActivitySyncPending = false
        guard isBotModeLoaded else { return }
        var rows: [BotSessionSignal] = []
        var seen = Set<String>()
        var railRows: [BotSessionSignal] = []
        var railSeen = Set<ProfileScopedID>()
        func add(_ sessions: [HermesSession]) {
            rows.reserveCapacity(rows.count + sessions.count)
            for session in sessions {
                let signal = BotSessionSignal(session)
                if seen.insert(session.id).inserted { rows.append(signal) }
                let key = ProfileScopedID(profileID: session.profileID ?? profileScopeID, resourceID: session.id)
                if railSeen.insert(key).inserted { railRows.append(signal) }
            }
        }
        // Event-patched lists first, so a stale scan row never overrides them.
        add(sessions)
        add(pinnedSessions)
        switch allBotSessionsState {
        case .ready(let all), .stale(let all, _): add(all)
        case .loading, .empty, .unavailable, .failed: break
        }
        var attention: [String: String?] = [:]
        for (sessionID, request) in sessionAttention {
            attention[rowSessionID(sessionID)] = request.ownerProfileID
        }
        botMode.updateActivitySignals(
            BotActivitySignals(sessions: rows, attention: attention, scopeProfileID: profileScopeID),
            railSessions: railRows, prompts: sidebarPrompts(sessionAttention))
    }
}
