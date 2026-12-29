import Foundation
import Testing

@testable import Herm

struct AgentRelationshipTests {
    private func bot(_ id: String, section: String? = nil) -> BotSummary {
        var bot = BotSummary(
            id: id, name: id, title: nil, description: nil, model: nil, isActive: false, chat: nil,
            avatarURL: nil, preview: nil, lastActive: nil, isHidden: false, hasAvatar: false, isDefault: false)
        bot.sectionID = section
        bot.sectionName = "Studio"
        return bot
    }

    private func room(_ profiles: [String]) -> GroupRoom {
        GroupRoom(
            id: "studio", name: "Studio",
            members: profiles.map {
                .init(memberID: $0, profile: $0, handle: "alias", displayName: nil, isRemote: $0 == "remote")
            }, updatedAt: .distantPast)
    }

    @Test func onlyLocalVisibleProfilesConnectAndEvidenceKeepsItsKind() {
        let bots = [bot("a", section: "studio"), bot("b", section: "studio"), bot("remote"), bot("alias")]
        let branches = AgentRelationship.branches(
            for: bots[0], visible: bots, rooms: [room(["a", "b", "remote", "b", "filtered"])])
        #expect(branches.map(\.id) == [.folder("studio"), .room("studio")])
        #expect(branches.map { $0.peers.map(\.id) } == [["b"], ["b"]])
        #expect(AgentRelationship.branches(for: bots[2], visible: bots, rooms: [room(["remote", "b"])]).isEmpty)
    }

    @Test func namesProximityAndSingleMembershipDoNotCreateEdges() {
        let a = bot("a", section: "one")
        let b = bot("b", section: "two")
        #expect(AgentRelationship.branches(for: a, visible: [a, b], rooms: [room(["b"])]).isEmpty)
        #expect(AgentRelationship.branches(for: a, visible: [a], rooms: [room(["a", "b"])]).isEmpty)
    }
}
