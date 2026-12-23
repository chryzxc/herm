import XCTest

@testable import Herm

final class SidebarAgentGroupingTests: XCTestCase {
    func testAgentDetailUsesMatchingLiveWorkAndNewestActivity() {
        let agent = bot("one", activeAt: 10)
        let latest = session("child", profile: "one", at: 20)
        let work = [
            BotLiveWork(profileID: "two", status: .blocked, detail: "Other request"),
            BotLiveWork(profileID: "one", status: .working, title: "Review", detail: " "),
            BotLiveWork(profileID: "one", status: .blocked, detail: "Confirm edit"),
        ]
        let waiting = SessionAgentDetail(bot: agent, status: .blocked, work: work, latest: latest)
        XCTAssertEqual(waiting.preview, "Confirm edit")
        XCTAssertEqual(waiting.date, latest.lastUpdatedAt)
        XCTAssertEqual(SessionAgentDetail(bot: agent, status: .working, work: work, latest: nil).preview, "Review")
        XCTAssertNil(SessionAgentDetail(bot: agent, status: .blocked, work: [], latest: latest).preview)
        XCTAssertNil(SessionAgentDetail(bot: agent, status: .idle, work: work, latest: latest).preview)
        // Another session's work stays on that session's row, not the main chat's.
        let other = [BotLiveWork(profileID: "one", sessionID: "child", status: .working, title: "Side task")]
        XCTAssertNil(SessionAgentDetail(bot: agent, status: .working, work: other, latest: latest).preview)
        let main = [BotLiveWork(profileID: "one", sessionID: "one-main", status: .working, title: "Main task")]
        XCTAssertEqual(
            SessionAgentDetail(bot: agent, status: .working, work: main, latest: latest).preview, "Main task")
    }

    func testGroupScopeMatchesLocalMemberNotRemoteNamesake() {
        let room = GroupRoom(
            id: "room", name: "Team",
            members: [
                .init(memberID: "a", profile: "one", handle: "first", displayName: nil),
                .init(memberID: "b", profile: "two", handle: "second", displayName: nil, isRemote: true),
            ], updatedAt: .distantPast)
        XCTAssertTrue(BotChatsOrdering.includes(room, profile: nil))
        XCTAssertTrue(BotChatsOrdering.includes(room, profile: "one"))
        XCTAssertFalse(BotChatsOrdering.includes(room, profile: "two"))
        XCTAssertFalse(BotChatsOrdering.includes(room, profile: "absent"))
    }

    private func session(
        _ id: String, profile: String?, at seconds: TimeInterval, isWorking: Bool = false
    ) -> HermesSession {
        HermesSession(
            id: id, profileID: profile, title: id, preview: "", startedAt: nil,
            updatedAt: Date(timeIntervalSince1970: seconds), messageCount: 1, source: "desktop",
            isWorking: isWorking)
    }

    func testScopedRowsReplaceScanCopyAndAdoptSelectedProfile() {
        let all = [
            session("a", profile: "default", at: 10),
            session("b", profile: "coder", at: 30),
            session("a", profile: "coder", at: 5),
        ]
        let scoped = [session("a", profile: nil, at: 40, isWorking: true)]
        let merged = SidebarAgentGrouping.merged(all: all, scoped: scoped, scopeProfileID: "default")

        XCTAssertEqual(merged.map(\.id), ["a", "b", "a"])
        XCTAssertTrue(merged[0].isWorking)
        XCTAssertEqual(merged[2].profileID, "coder")
    }

    func testSessionsByBotGroupsByProfileAndFallsBackToDefaultBot() {
        let bots = [bot("default", isDefault: true), bot("coder")]
        let rows = [
            session("a", profile: "coder", at: 10),
            session("b", profile: nil, at: 30),
            session("c", profile: "coder", at: 20),
            session("d", profile: "default", at: 5),
            session("e", profile: "gone", at: 50),
        ]

        let grouped = SidebarAgentGrouping.sessionsByBot(rows, scopeProfileID: nil, bots: bots)
        XCTAssertEqual(grouped["coder"]?.map(\.id), ["c", "a"])
        XCTAssertEqual(grouped["default"]?.map(\.id), ["b", "d"])
        XCTAssertEqual(grouped.count, 2)

        let scoped = SidebarAgentGrouping.sessionsByBot(rows, scopeProfileID: "coder", bots: bots)
        XCTAssertEqual(scoped["coder"]?.map(\.id), ["b", "c", "a"])
    }

    @MainActor
    func testAgentGroupingTracksScopeDefaultAndLiveChanges() {
        let groups = SidebarAgentSessions()
        let roster = [bot("one", isDefault: true), bot("two")]
        let rows = [session("a", profile: nil, at: 10)]
        XCTAssertEqual(groups.groups(rows, scopeProfileID: nil, bots: roster)["one"], rows)
        XCTAssertEqual(groups.groups(rows, scopeProfileID: "two", bots: roster)["two"], rows)
        let changed = [bot("one"), bot("two", isDefault: true)]
        XCTAssertEqual(groups.groups(rows, scopeProfileID: nil, bots: changed)["two"], rows)
        let active = [session("a", profile: nil, at: 15, isWorking: true)]
        XCTAssertEqual(groups.groups(active, scopeProfileID: nil, bots: changed)["two"], active)
        XCTAssertTrue(groups.groups(active, scopeProfileID: nil, bots: []).isEmpty)
    }

    @MainActor
    func testRecentInspectorProjectionUpdatesForTheOpenSessionAndScope() {
        let projection = RecentSessionBotProjection()
        let roster = [bot("default", isDefault: true), bot("coder")]
        let scanned = [session("a", profile: "default", at: 10), session("b", profile: "coder", at: 20)]
        let scoped = [session("c", profile: nil, at: 30)]
        projection.update(
            .init(
                scanned: scanned, scoped: scoped, scopeProfileID: "default", openSessionID: "b", roster: roster))
        XCTAssertEqual(projection.bots.map(\.id), ["default"])
        XCTAssertEqual(projection.sessionsByBot["default"]?.map(\.id), ["c", "a"])

        projection.update(
            .init(
                scanned: scanned, scoped: scoped, scopeProfileID: "coder", openSessionID: "a", roster: roster))
        XCTAssertEqual(projection.bots.map(\.id), ["coder"])
        XCTAssertEqual(projection.sessionsByBot["coder"]?.map(\.id), ["c", "b"])
    }

    func testNewestFirstSortBreaksDateTiesByIDOrInputOrder() {
        let undated = HermesSession(
            id: "u", profileID: nil, title: "u", preview: "", startedAt: nil,
            updatedAt: nil, messageCount: 1, source: "desktop")
        let rows = [
            session("c", profile: nil, at: 10), undated, session("a", profile: nil, at: 10),
            session("b", profile: nil, at: 20),
        ]

        XCTAssertEqual(
            SidebarAgentGrouping.sortedNewestFirst(rows, tieBreakByID: true).map(\.id), ["b", "a", "c", "u"])
        XCTAssertEqual(
            SidebarAgentGrouping.sortedNewestFirst(rows, tieBreakByID: false).map(\.id), ["b", "c", "a", "u"])
    }

    private func bot(_ id: String, activeAt seconds: TimeInterval? = nil, isDefault: Bool = false) -> BotSummary {
        let chat = seconds.map {
            BotChatReference(sessionID: "\(id)-main", profileID: id, lastActive: Date(timeIntervalSince1970: $0))
        }
        return BotSummary(
            id: id, name: id, title: nil, description: nil, model: nil, provider: nil,
            isActive: true, chat: chat, avatarURL: nil, preview: nil, lastActive: nil, isHidden: false,
            hasAvatar: false,
            isDefault: isDefault)
    }

    func testBotsPageListsNewestChatFirstAndKeepsRosterOrderForIdleBots() {
        let bots = [bot("default"), bot("writer", activeAt: 10), bot("idle"), bot("coder", activeAt: 50)]
        let room = GroupRoom(id: "team", name: "Team", members: [], updatedAt: .distantPast)
        let items = BotChatsOrdering.items(bots, rooms: [(room, Date(timeIntervalSince1970: 30))])
        XCTAssertEqual(
            items.map(\.id), ["bot:coder", "room:team", "bot:writer", "bot:default", "bot:idle"])
    }

    func testBotsPageOpensOpenBotElseLastUsedElseDefault() {
        let bots = [bot("writer"), bot("main", isDefault: true), bot("coder")]
        XCTAssertNil(BotChatsOrdering.initialBot(bots, activeID: "coder", lastID: "writer"))
        XCTAssertEqual(BotChatsOrdering.initialBot(bots, activeID: nil, lastID: "coder")?.id, "coder")
        XCTAssertEqual(BotChatsOrdering.initialBot(bots, activeID: "gone", lastID: "gone")?.id, "main")
        XCTAssertNil(BotChatsOrdering.initialBot([], activeID: nil, lastID: nil))
    }

    @MainActor
    func testRosterUpdateTracksMainChatsHiddenFromChats() {
        BotMentions.update(bots: [bot("writer", activeAt: 10), bot("idle")], avatars: [:])
        XCTAssertEqual(BotMentions.mainChatSessionIDs, ["writer-main"])
        BotMentions.update(bots: [], avatars: [:])
        XCTAssertTrue(BotMentions.mainChatSessionIDs.isEmpty)
    }

    func testMainChatAndSessionsReportWorkSeparately() {
        let now = Date()
        let main = BotChatReference(sessionID: "main", profileID: "coder", lastActive: now)
        var bot = BotSummary(
            id: "coder", name: "coder", title: nil, description: nil, model: nil,
            isActive: true, chat: main, recentSession: main, avatarURL: nil, preview: nil, lastActive: now,
            isHidden: false, hasAvatar: false, isDefault: false)
        // A busy main chat is Bots-page work only; its watermark is not session activity.
        bot.mainChatBusy = true
        XCTAssertTrue(bot.isMainChatWorking)
        XCTAssertNil(bot.sessionsLastActive)
        XCTAssertFalse(bot.isSessionWorking)

        bot.mainChatBusy = false
        bot.sessionsBusy = true
        XCTAssertFalse(bot.isMainChatWorking)
        XCTAssertTrue(bot.isSessionWorking)
    }
}
