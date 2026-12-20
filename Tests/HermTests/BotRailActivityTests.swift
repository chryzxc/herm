import Testing

@testable import Herm

struct BotRailActivityTests {
    @Test @MainActor func mainChatFaceUsesTheScopedTurnAndPrompt() {
        let first = BotChatReference(sessionID: "shared", profileID: "first")
        let second = BotChatReference(sessionID: "shared", profileID: "second")
        let activity = CanonicalBotChatActivity()
        activity.setChats([first, second])
        activity.record(sessionID: "ordinary", profileID: first.profileID, state: .running)
        #expect(activity.mood(for: first, prompt: nil) == .idle)
        activity.record(sessionID: first.sessionID, profileID: first.profileID, state: .running)
        #expect(activity.mood(for: first, prompt: nil) == .tool)
        #expect(activity.mood(for: second, prompt: nil) == .idle)
        #expect(activity.mood(for: first, prompt: .needsClarification) == .clarify)
        #expect(activity.mood(for: first, prompt: .needsApproval) == .approval)
        activity.record(sessionID: first.sessionID, profileID: first.profileID, state: .finished)
        #expect(activity.mood(for: first, prompt: nil) == .done)
        activity.reset()
        #expect(activity.mood(for: first, prompt: nil) == .idle)
    }

    @Test @MainActor func sameIDAcrossProfilesTransitionsIndependently() {
        let bot = BotSummary(
            id: "pilot", name: "pilot", title: nil, description: nil, model: nil, isActive: false,
            chat: BotChatReference(sessionID: "main", profileID: "pilot"), avatarURL: nil, preview: nil,
            lastActive: nil, isHidden: false, hasAvatar: false, isDefault: false)
        func row(_ profile: String, working: Bool) -> HermesSession {
            HermesSession(
                id: "main", profileID: profile, title: "main", preview: "", startedAt: nil,
                messageCount: 1, source: "cli", isWorking: working)
        }
        func check(chat: Bool, botWorking: Bool, chatsExpected: Bool, botsExpected: Bool) {
            let rows = [row("other", working: chat), row("pilot", working: botWorking)]
            let chats = ChatRailActivityModel.peerActivity(
                sessions: rows, bots: [bot], foregroundWorking: false, connected: true)
            let bots = BotRailActivity(
                sessions: rows, bots: [bot], hasWorkingRooms: false, hasBlockedRooms: false,
                unreadRooms: 0, connected: true)
            #expect(chats.isWorking == chatsExpected)
            #expect(bots.working == botsExpected)
        }
        check(chat: true, botWorking: false, chatsExpected: true, botsExpected: false)
        check(chat: true, botWorking: true, chatsExpected: true, botsExpected: true)
        check(chat: true, botWorking: false, chatsExpected: true, botsExpected: false)
        check(chat: false, botWorking: true, chatsExpected: false, botsExpected: true)
    }

    @Test @MainActor func foregroundStatusDoesNotMarkOtherProfiles() {
        let ordinary = HermesSession(
            id: "main", profileID: "other", title: "main", preview: "", startedAt: nil,
            messageCount: 1, source: "cli")
        let foreground = ChatRailActivityModel.foregroundSessionID(
            profileID: ordinary.profileID, activeProfileID: "pilot", foregroundBot: "pilot", activeSessionID: "main")
        let status = SidebarSessionStatusResolver.resolve(
            session: ordinary, summary: nil, activeSessionID: foreground, activeStatus: .working,
            attention: nil, seenAt: nil, isProfileBaselined: false)
        #expect(status == .none)
        #expect(
            ChatRailActivityModel.foregroundSessionID(
                profileID: "other", activeProfileID: "other", foregroundBot: nil, activeSessionID: "main") == "main")
    }

    @Test func indexedPeerDoesNotSuppressPollWithoutLiveEvent() {
        var bot = BotSummary(
            id: "pilot", name: "pilot", title: nil, description: nil, model: nil, isActive: false,
            chat: BotChatReference(sessionID: "main", profileID: "pilot"), avatarURL: nil, preview: nil,
            lastActive: nil, isHidden: false, hasAvatar: false, isDefault: false)
        bot.mainChatBusy = true
        let row = HermesSession(
            id: "main", profileID: "pilot", title: "main", preview: "", startedAt: nil,
            messageCount: 1, source: "cli")
        let activity = BotRailActivity(
            sessions: [row], bots: [bot], hasWorkingRooms: false, hasBlockedRooms: false,
            unreadRooms: 0, connected: true)
        #expect(activity.working)
    }

    @Test func qualifiedAttentionMatchesTheBotProfile() {
        let bot = BotSummary(
            id: "pilot", name: "pilot", title: nil, description: nil, model: nil, isActive: false,
            chat: BotChatReference(sessionID: "main", profileID: "pilot"), avatarURL: nil, preview: nil,
            lastActive: nil, isHidden: false, hasAvatar: false, isDefault: false)
        let rows = ["pilot", "other"].map { BotSessionSignal(id: "main", profileID: $0) }
        let activity = BotRailActivity(
            signals: BotActivitySignals(sessions: rows, attention: ["main": "pilot"]), bots: [bot],
            hasWorkingRooms: false, hasBlockedRooms: false, unreadRooms: 0, connected: true)
        #expect(activity.needsAttention)
        let onlyOtherRow = BotRailActivity(
            signals: BotActivitySignals(sessions: [rows[1]], attention: ["main": "pilot"]), bots: [bot],
            hasWorkingRooms: false, hasBlockedRooms: false, unreadRooms: 0, connected: true)
        #expect(onlyOtherRow.needsAttention)
    }

    @Test func ambiguousRosterOnlyLiveStatusDoesNotMarkBots() {
        let bot = BotSummary(
            id: "pilot", name: "pilot", title: nil, description: nil, model: nil, isActive: false,
            chat: BotChatReference(sessionID: "main", profileID: "pilot"), avatarURL: nil, preview: nil,
            lastActive: nil, isHidden: false, hasAvatar: false, isDefault: false)
        let other = BotSummary(
            id: "other", name: "other", title: nil, description: nil, model: nil, isActive: false,
            chat: nil, recentSession: BotChatReference(sessionID: "main", profileID: "other"), avatarURL: nil,
            preview: nil, lastActive: nil, isHidden: false, hasAvatar: false, isDefault: false)
        for status in [BotLiveSessionStatus.working, .waiting] {
            let activity = BotRailActivity(
                live: ["main": status], bots: [bot, other], hasWorkingRooms: false,
                hasBlockedRooms: false, unreadRooms: 0, connected: true)
            #expect(!activity.working)
            #expect(!activity.needsAttention)
        }
    }

    @Test func peerSettlementOverridesStaleModelSignal() {
        let bot = BotSummary(
            id: "pilot", name: "pilot", title: nil, description: nil, model: nil, isActive: false,
            chat: BotChatReference(sessionID: "main", profileID: "pilot"), avatarURL: nil, preview: nil,
            lastActive: nil, isHidden: false, hasAvatar: false, isDefault: false)
        let settled = HermesSession(
            id: "main", profileID: "pilot", title: "main", preview: "", startedAt: nil,
            messageCount: 1, source: "cli")
        let bots = BotRailActivity(
            signals: BotActivitySignals(sessions: [BotSessionSignal(id: "main", profileID: "pilot", isWorking: true)]),
            sessions: [settled], bots: [bot], hasWorkingRooms: false, hasBlockedRooms: false,
            unreadRooms: 0, connected: true)
        #expect(!bots.working)
    }

    @Test @MainActor func railSignalsKeepSameIDProfilesAcrossIncrementalUpdates() {
        let model = BotModeModel()
        let ordinary = BotSessionSignal(id: "main", profileID: "other", isWorking: true)
        let bot = BotSessionSignal(id: "main", profileID: "pilot")
        model.updateActivitySignals(
            BotActivitySignals(sessions: [ordinary]), railSessions: [ordinary, bot])
        model.updateActivitySession(BotSessionSignal(id: "main", profileID: "pilot", isWorking: true))
        #expect(model.railActivitySignals.sessions.count == 2)
        #expect(model.railActivitySignals.sessions.allSatisfy { $0.isWorking })
        model.updateActivitySession(bot)
        #expect(model.railActivitySignals.sessions.first(where: { $0.profileID == "other" })?.isWorking == true)
        #expect(model.railActivitySignals.sessions.first(where: { $0.profileID == "pilot" })?.isWorking == false)
    }

    @Test func unreadIsIndependentOfWorkingAndAttentionAcrossGateways() {
        var activity = BotRailActivity()
        activity.merge(
            BotRailActivity(
                hasWorkingRooms: true, hasBlockedRooms: false,
                unreadRooms: 1, connected: true))
        #expect(activity.state == .running)
        activity.merge(
            BotRailActivity(
                hasWorkingRooms: false, hasBlockedRooms: true,
                unreadRooms: 2, connected: true))
        #expect(activity.state == .approval)
        #expect(activity.working)
        #expect(activity.unreadCount == 3)
    }

    @Test func ordinaryChatDoesNotMarkBotsRunning() {
        let bot = BotActivityBoardTests.bot("pilot")
        let board = BotActivityBoard.resolve(
            roster: [bot], live: [:],
            signals: BotActivitySignals(sessions: [
                BotSessionSignal(id: "ordinary-chat", profileID: bot.id, isWorking: true)
            ]))
        let activity = BotRailActivity(
            signals: BotActivitySignals(sessions: [
                BotSessionSignal(id: "ordinary-chat", profileID: bot.id, isWorking: true)
            ]), bots: [bot], hasWorkingRooms: false, hasBlockedRooms: false,
            unreadRooms: 0, connected: true)
        #expect(board.status(of: bot.id) == .working)
        #expect(!activity.working)
    }

    @Test func disconnectedSourcesDoNotShowLiveMarks() {
        let activity = BotRailActivity(
            hasWorkingRooms: true, hasBlockedRooms: true,
            unreadRooms: 2, connected: false)
        #expect(activity.state == nil)
        #expect(activity.unreadCount == 2)
    }

    @Test func multipleUnreadSessionsForOneBotShareOneBadgeEntry() {
        let bot = BotActivityBoardTests.bot("default")
        let rows = ["a", "b"].map {
            HermesSession(
                id: $0, profileID: bot.id, title: $0, preview: "", startedAt: nil,
                messageCount: 1, source: "kanban", hasUnreadUpdate: true)
        }
        let activity = BotRailActivity(
            sessions: rows, bots: [bot], hasWorkingRooms: false,
            hasBlockedRooms: false, unreadRooms: 1, connected: true)
        #expect(activity.unreadCount == 2)
    }

    @Test func scopedActivitySources() {
        let bot = BotSummary(
            id: "pilot", name: "pilot", title: nil, description: nil, model: nil, isActive: false,
            chat: BotChatReference(sessionID: "main", profileID: "pilot"),
            worker: BotWorkerReference(sessionID: "worker", source: nil, title: nil, lastActive: nil),
            avatarURL: nil, preview: nil, lastActive: nil, isHidden: false, hasAvatar: false, isDefault: false)
        func activity(
            _ id: String, profile: String = "pilot", live: BotLiveSessionStatus = .working
        ) -> BotRailActivity {
            BotRailActivity(
                signals: BotActivitySignals(sessions: [BotSessionSignal(id: id, profileID: profile)]),
                live: [id: live], bots: [bot], hasWorkingRooms: false, hasBlockedRooms: false,
                unreadRooms: 0, connected: true)
        }
        #expect(activity("main").working)
        #expect(activity("worker").working)
        #expect(!activity("ordinary").working)
        #expect(!activity("main", profile: "other").working)
        #expect(activity("main", live: .waiting).needsAttention)
        #expect(!activity("main", live: .idle).working)
    }

    @Test func ownershipUsesScopedPointersAndExplicitWorkerRows() {
        let bot = BotSummary(
            id: "pilot", name: "pilot", title: nil, description: nil, model: nil, isActive: false,
            chat: BotChatReference(sessionID: "main", profileID: "pilot"), avatarURL: nil, preview: nil,
            lastActive: nil, isHidden: false, hasAvatar: false, isDefault: false)
        let ownership = BotRailSessionOwnership(bots: [bot])
        #expect(ownership.owner(id: "main", profileID: "pilot") == "pilot")
        #expect(ownership.owner(id: "main", profileID: "other") == nil)
        #expect(ownership.owner(id: "ordinary", profileID: "pilot") == nil)
        #expect(ownership.owner(id: "worker", profileID: "pilot", worker: true) == "pilot")
        let signals = [BotSessionSignal(id: "alias", profileID: "pilot", isWorker: true)]
        #expect(ownership.foregroundOwner(ids: ["runtime", "main"], profileID: "pilot", signals: []) == "pilot")
        #expect(ownership.foregroundOwner(ids: ["runtime", "alias"], profileID: "pilot", signals: signals) == "pilot")
        #expect(ownership.foregroundOwner(ids: ["runtime", "main"], profileID: "other", signals: []) == nil)
    }

    @Test @MainActor func peerRowsAndRoomsRemainIndependentAcrossTransitions() {
        let bot = BotSummary(
            id: "pilot", name: "pilot", title: nil, description: nil, model: nil, isActive: false,
            chat: BotChatReference(sessionID: "main", profileID: "pilot"),
            worker: BotWorkerReference(sessionID: "worker", source: nil, title: nil, lastActive: nil),
            avatarURL: nil, preview: nil, lastActive: nil, isHidden: false, hasAvatar: false, isDefault: false)
        func row(_ id: String, profile: String = "pilot", source: String = "cli", working: Bool = true)
            -> HermesSession
        {
            HermesSession(
                id: id, profileID: profile, title: id, preview: "", startedAt: nil,
                messageCount: 1, source: source, isWorking: working)
        }
        func chats(_ rows: [HermesSession], roster: [BotSummary]? = nil) -> ChatRailActivity {
            ChatRailActivityModel.peerActivity(
                sessions: rows, bots: roster ?? [bot], foregroundWorking: false, connected: true)
        }
        let botRows = [row("main"), row("worker", source: "kanban")]
        #expect(!chats(botRows).isWorking)
        #expect(chats([row("main", profile: "other")]).isWorking)
        #expect(chats([row("main")], roster: []).isWorking)
        let roomOnly = BotRailActivity(
            hasWorkingRooms: true, hasBlockedRooms: false, unreadRooms: 0, connected: true)
        #expect(roomOnly.working)
        #expect(!chats([]).isWorking)
        let ordinary = row("ordinary")
        #expect(chats(botRows + [ordinary]).isWorking)
        let bots = BotRailActivity(
            sessions: botRows + [ordinary], bots: [bot], hasWorkingRooms: false,
            hasBlockedRooms: false, unreadRooms: 0, connected: true)
        #expect(bots.working)
        let collision = BotRailActivity(
            signals: BotActivitySignals(sessions: [
                BotSessionSignal(id: "main", profileID: "pilot"),
                BotSessionSignal(id: "main", profileID: "other", isWorking: true),
            ]), live: ["main": .working], bots: [bot], hasWorkingRooms: false,
            hasBlockedRooms: false, unreadRooms: 0, connected: true)
        #expect(!collision.working)
        #expect(!chats([row("ordinary", working: false)]).isWorking)
        #expect(ChatRailActivity(merging: [chats([]), chats([ordinary])]).isWorking)
    }
}
