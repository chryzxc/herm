import RealityKit
import Testing

@testable import Herm

struct OfficeSceneFeatureTests {
    @Test func alertsOnlyWhenReportedStatusTurnsBlocked() {
        let old: [String: OfficeAgentStatus] = ["a": .working, "b": .blocked, "c": .stale]
        let new: [String: OfficeAgentStatus] = ["a": .blocked, "b": .blocked, "c": .blocked, "d": .blocked]
        #expect(OfficeBotReaction.newlyBlocked(from: old, to: new) == ["a"])
    }

    @Test func heatCountsWorkingBotsInTheSmallestRoom() {
        let rooms: [OfficePreviewLayout.Footprint] = [
            .init(name: "wing", center: [0, 0], size: [20, 20]),
            .init(name: "cafe", center: [2, 2], size: [4, 4]),
        ]
        let dots: [OfficeSceneMap.Dot] = [
            .init(id: "a", point: [2, 2], status: .working),
            .init(id: "b", point: [3, 1], status: .blocked),
            .init(id: "c", point: [-5, -5], status: .reviewing),
            .init(id: "d", point: [-5, -5], status: .idle),
            .init(id: "e", point: [50, 50], status: .working),
        ]
        #expect(
            OfficeRoomHeat.make(rooms: rooms, dots: dots) == [
                .init(room: 0, count: 1, status: .reviewing), .init(room: 1, count: 2, status: .blocked),
            ])
    }

    @Test func handoffLinksFollowOriginSessions() {
        let lead = OfficePreviewAgentPresentation(
            id: "lead", name: "Lead", tasks: [],
            reportedWork: [BotLiveWork(profileID: "lead", sessionID: "s1", status: .working)])
        let helper = OfficePreviewAgentPresentation(
            id: "helper", name: "Helper", tasks: [],
            reportedWork: [
                BotLiveWork(profileID: "helper", sessionID: "s2", status: .working, originSessionID: "s1"),
                BotLiveWork(profileID: "helper", sessionID: "s3", status: .working, originSessionID: "unknown"),
            ])
        #expect(OfficeHandoffLink.make(agents: [lead, helper]) == [.init(from: "lead", to: "helper")])
    }

    @Test func deskEventsCarryTheReportingBot() {
        let item = LatestActivityItem(
            id: "1", sessionID: "s", sessionTitle: "Session", state: "running", activityName: "Read",
            timestamp: .now, profileID: "coder")
        let events = OfficeDeskEvent.recent(activity: [item], handoffs: [], tasks: [], originTitles: [:])
        #expect(events.first?.agentID == "coder")
    }

    @MainActor @Test func idleSpotsReachEveryWorkingRoom() {
        let authored = OfficeDesignSceneBuilder().build(in: Entity())
        let covered = Set(
            authored.leisureSpots.compactMap {
                authored.rooms.smallestRoom(containing: [$0.station.position.x, $0.station.position.z])
            }.map { authored.rooms[$0].name })
        let missing = authored.rooms.filter { $0.area >= 9 && !covered.contains($0.name) }.map(\.name)
        #expect(missing.isEmpty, "rooms without an idle spot: \(missing)")
    }
}
