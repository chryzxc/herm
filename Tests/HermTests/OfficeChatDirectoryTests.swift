import Foundation
import Testing

@testable import Herm

struct OfficeChatDirectoryTests {
    private func bot(_ id: String, hidden: Bool = false) -> BotSummary {
        BotSummary(
            id: id, name: id, title: nil, description: nil, model: nil, isActive: false,
            chat: BotChatReference(sessionID: "main-\(id)", profileID: id), avatarURL: nil,
            preview: nil, lastActive: nil, isHidden: hidden, hasAvatar: false, isDefault: false)
    }

    private func row(_ profile: String?, _ id: String, source: String = "cli") -> HermesSession {
        HermesSession(
            id: id, profileID: profile, title: id, preview: "", startedAt: nil, messageCount: 0, source: source)
    }

    @Test func scopesAndDeduplicatesVisibleConversations() {
        let directory = OfficeChatDirectory(
            bots: [bot("alpha"), bot("beta"), bot("hidden", hidden: true)],
            index: OfficeSessionIndex([
                row("alpha", "shared"), row("beta", "shared"), row("beta", "shared"),
                row("alpha", "main-alpha"), row("beta", "main-alpha"), row("hidden", "secret"),
                row(nil, "unowned"), row("alpha", "worker", source: "kanban"),
            ]), rooms: [], query: "")
        #expect(directory.entries.map(\.id) == ["alpha", "beta"])
        #expect(directory.entries.map { $0.sessions.map(\.id) } == [["shared"], ["shared", "main-alpha"]])
    }

    @Test func searchIncludesMembersAndMatchingSessionTitles() {
        let room = GroupRoom(
            id: "room", name: "Studio",
            members: [.init(memberID: "one", profile: "alpha", handle: "alpha", displayName: "Builder")],
            updatedAt: .now)
        let directory = OfficeChatDirectory(
            bots: [bot("alpha"), bot("beta")],
            index: OfficeSessionIndex([row("alpha", "Builder notes"), row("alpha", "Other")]),
            rooms: [room], query: "  BUILD  ")
        #expect(directory.rooms == [room])
        #expect(directory.entries.map(\.id) == ["alpha"])
        #expect(directory.entries.first?.sessions.map(\.id) == ["Builder notes"])
    }

    @Test func cameraCyclesAttentionFirstAndHandlesDepartures() {
        let working = OfficePreviewAgentPresentation(
            id: "one", name: "One", tasks: [], liveWork: BotLiveWork(profileID: "one", status: .working))
        let blocked = OfficePreviewAgentPresentation(
            id: "two", name: "Two", tasks: [], liveWork: BotLiveWork(profileID: "two", status: .blocked))
        let idle = OfficePreviewAgentPresentation(id: "three", name: "Three", tasks: [])
        let groups = OfficeDeskWorkGroups(agents: [working, idle, blocked], kanbanCurrent: false)
        #expect(groups.adjacent(to: nil, forward: true) == blocked)
        #expect(groups.adjacent(to: blocked.id, forward: false) == working)
        #expect(groups.adjacent(to: working.id, forward: true) == blocked)
        #expect(groups.adjacent(to: "gone", forward: false) == working)
        #expect(OfficeDeskWorkGroups(agents: [idle], kanbanCurrent: true).adjacent(to: nil, forward: true) == nil)
    }
}
