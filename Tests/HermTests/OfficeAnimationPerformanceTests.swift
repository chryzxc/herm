import AppKit
import QuartzCore
import Testing

@testable import Herm

@MainActor
struct OfficeAnimationPerformanceTests {
    @Test func musicAndSceneShareVisibility() {
        for compact in [true, false] {
            for desk in [true, false] {
                #expect(!OfficePreviewView.sceneVisible(host: false, compact: compact, desk: desk))
                #expect(OfficePreviewView.sceneVisible(host: true, compact: compact, desk: desk) == !(compact && desk))
            }
        }
    }

    @Test func bubblesRunOnlyTheLoopsVisibleAtTheirCurrentTier() throws {
        let agent = OfficePreviewAgentPresentation(
            id: "worker", name: "Worker", tasks: [],
            liveWork: BotLiveWork(profileID: "worker", status: .working))
        let bubble = OfficePreviewTaskBubble(frame: CGRect(x: 0, y: 0, width: 180, height: 80))
        let layer = try #require(bubble.layer)
        bubble.update(agent: agent, reduceMotion: false, isDataCurrent: true)
        #expect(loops(in: layer).isEmpty)
        bubble.setVisible(true)
        #expect(loops(in: layer) == ["pulse", "sweep"])
        for tier in [OfficePreviewTaskBubble.Tier.overview, .compact, .dot] {
            bubble.setTier(tier)
            #expect(loops(in: layer) == ["pulse"])
        }
        bubble.setTier(.full)
        bubble.hostVisible = false
        #expect(loops(in: layer).isEmpty)
        bubble.hostVisible = true
        #expect(loops(in: layer) == ["pulse", "sweep"])
        bubble.update(agent: agent, reduceMotion: true, isDataCurrent: true)
        #expect(loops(in: layer).isEmpty)
        bubble.update(agent: agent, reduceMotion: false, isDataCurrent: true)
        #expect(loops(in: layer) == ["pulse", "sweep"])
        bubble.setVisible(false)
        #expect(loops(in: layer).isEmpty)
    }

    @Test func idleBubblesFloatOnlyWhileVisible() throws {
        let agent = OfficePreviewAgentPresentation(id: "worker", name: "Worker", tasks: [])
        let bubble = OfficePreviewTaskBubble(frame: .zero)
        let layer = try #require(bubble.layer)
        bubble.update(agent: agent, reduceMotion: false, isDataCurrent: true)
        bubble.setActivity("Reading")
        #expect(loops(in: layer).isEmpty)
        bubble.setVisible(true)
        #expect(loops(in: layer) == ["bob"])
        bubble.setVisible(false)
        #expect(loops(in: layer).isEmpty)
    }

    private func loops(in layer: CALayer) -> Set<String> {
        var loops = Set(layer.animationKeys() ?? []).intersection(["bob", "pulse", "sweep"])
        for child in layer.sublayers ?? [] { loops.formUnion(self.loops(in: child)) }
        return loops
    }

    @Test func motionInputsRespectTaskFreshnessAndLiveWorkPrecedence() {
        let task = KanbanTaskSummary(
            id: "card", title: "Check build", status: "  In_Progress ", detail: nil, priority: nil, assignee: "worker")
        var agent = OfficePreviewAgentPresentation(id: "worker", name: "Worker", tasks: [OfficePreviewTaskData(task)])
        let running = OfficeAvatarMotion(agent, isDataCurrent: true)
        #expect(running.identitySeed == agent.identitySeed)
        #expect(running.status == .working)
        #expect(running.location == .desk)
        #expect(running.phase == .implementing)
        #expect(!running.canWander)
        #expect(OfficeAvatarMotion(agent, isDataCurrent: false).status == .stale)
        agent.liveWork = BotLiveWork(profileID: "worker", status: .blocked)
        let blocked = OfficeAvatarMotion(agent, isDataCurrent: false)
        #expect(blocked.status == .blocked)
        #expect(blocked.phase == .implementing)
        #expect(blocked.identitySeed == running.identitySeed)
    }
}
