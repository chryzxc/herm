import Testing

@testable import Herm

struct BotRailActivityTests {
    @Test func unreadIsIndependentOfWorkingAndAttentionAcrossGateways() {
        var activity = BotRailActivity()
        activity.merge(
            BotRailActivity(
                board: BotActivityBoard(), hasWorkingRooms: true, hasBlockedRooms: false,
                unreadRooms: 1, connected: true))
        #expect(activity.state == .running)
        activity.merge(
            BotRailActivity(
                board: BotActivityBoard(), hasWorkingRooms: false, hasBlockedRooms: true,
                unreadRooms: 2, connected: true))
        #expect(activity.state == .approval)
        #expect(activity.working)
        #expect(activity.unreadCount == 3)
    }

    @Test func disconnectedSourcesDoNotShowLiveMarks() {
        let activity = BotRailActivity(
            board: BotActivityBoard(), hasWorkingRooms: true, hasBlockedRooms: true,
            unreadRooms: 2, connected: false)
        #expect(activity.state == nil)
        #expect(activity.unreadCount == 2)
    }

    @Test func multipleUnreadSessionsForOneBotShareOneBadgeEntry() {
        let bot = BotActivityBoardTests.bot("default")
        let rows = ["a", "b"].map {
            HermesSession(
                id: $0, profileID: bot.id, title: $0, preview: "", startedAt: nil,
                messageCount: 1, source: "herm", hasUnreadUpdate: true)
        }
        let activity = BotRailActivity(
            board: BotActivityBoard(), sessions: rows, bots: [bot], hasWorkingRooms: false,
            hasBlockedRooms: false, unreadRooms: 1, connected: true)
        #expect(activity.unreadCount == 2)
    }
}
