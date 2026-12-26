import AppKit
import QuartzCore
import RealityKit
import Testing

@testable import Herm

@MainActor
struct OfficeFrameTests {
    @Test func movingPointerDoesNotRelayoutText() throws {
        let agent = OfficePreviewAgentPresentation(
            id: "worker", name: "Worker", tasks: [],
            liveWork: BotLiveWork(profileID: "worker", status: .working))
        let bubble = OfficePreviewTaskBubble(frame: CGRect(x: 0, y: 0, width: 180, height: 80))
        bubble.update(agent: agent, reduceMotion: false, isDataCurrent: true)
        bubble.setTier(.full)
        bubble.layoutSubtreeIfNeeded()
        let tail = try #require(bubble.layer?.sublayers?.compactMap { $0 as? CAShapeLayer }.first)
        bubble.anchorX = 70
        #expect(tail.position == CGPoint(x: 70, y: 80))
        bubble.anchorX = 190
        #expect(tail.position.x == 168)
        #expect(!bubble.needsLayout)
    }

    @Test func sessionRefreshPreservesBoardButTaskChangesPropagate() {
        let bots = ["first", "second"].map {
            BotSummary(
                id: $0, name: $0, title: nil, description: nil, model: nil, isActive: false,
                chat: nil, avatarURL: nil, preview: nil, lastActive: nil, isHidden: false,
                hasAvatar: false, isDefault: false)
        }
        var task = KanbanTaskSummary(
            id: "item", title: "Build", status: "running", detail: nil, priority: nil, assignee: "first")
        let simulation = OfficePreviewSimulation(bots: bots, tasks: [task])
        let board = simulation.board
        let live = BotLiveWork(profileID: "second", status: .working)
        simulation.update(bots: bots, tasks: [task], liveWork: [live])
        #expect(simulation.board == board)
        #expect(simulation.agents.last?.liveWork == live)
        task.assignee = "second"
        simulation.update(bots: bots, tasks: [task])
        #expect(simulation.agents.first?.tasks.isEmpty == true)
        #expect(simulation.agents.last?.taskData?.id == task.id)
        #expect(simulation.board != board)
        #expect(simulation.board.map(OfficeBoardCount.init) == board.map(OfficeBoardCount.init))
        task.status = "blocked"
        simulation.update(bots: bots, tasks: [task])
        #expect(simulation.board.map(OfficeBoardCount.init) != board.map(OfficeBoardCount.init))
        simulation.update(bots: bots, tasks: [])
        #expect(simulation.agents.allSatisfy { $0.tasks.isEmpty })
        #expect(simulation.board.allSatisfy { $0.tasks.isEmpty })
    }
}
