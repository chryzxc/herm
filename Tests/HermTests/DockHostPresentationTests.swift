import AppKit
import Testing

@testable import Herm

@MainActor
struct DockHostPresentationTests {
    @Test func aReplacedObserversLateDetachKeepsTheNewWindowVisible() {
        let presentation = DockHostPresentation()
        let old = NSObject()
        let new = NSObject()
        presentation.update(window: nil, owner: ObjectIdentifier(old))
        // SwiftUI attaches the replacement before it dismantles the old observer.
        presentation.update(window: nil, owner: ObjectIdentifier(new))
        presentation.setDisplaysAsleep(false, window: nil)
        presentation.detach(owner: ObjectIdentifier(old))
        #expect(presentation.ownerForTesting == ObjectIdentifier(new))
        presentation.detach(owner: ObjectIdentifier(new))
        #expect(presentation.ownerForTesting == nil)
        #expect(!presentation.isVisible)
    }
}

@MainActor
struct EdgeIslandCrewTests {
    private func task(_ id: String, phase: EdgeNotchTask.Phase, profile: String?, current: Bool = true) -> EdgeNotchTask
    {
        EdgeNotchTask(
            id: id, title: id, phase: phase, statusLabel: "", detail: nil, updatedAt: nil, isCurrent: false,
            isStatusCurrent: current, session: nil, profileID: profile)
    }

    private func bot(_ id: String, isDefault: Bool = false) -> BotSummary {
        BotSummary(
            id: id, name: id, title: nil, description: nil, model: nil, provider: nil, isActive: true, chat: nil,
            avatarURL: nil, preview: nil, lastActive: nil, isHidden: false, hasAvatar: false, isDefault: isDefault)
    }

    @Test func activityMenuKeepsGatewayRowsDistinctAndExcludesStaleWork() {
        var local = task("shared", phase: .working, profile: "pilot")
        local.gatewayID = "local"
        var remote = local
        remote.gatewayID = "remote"
        let groups = EdgeIslandStatusStrip.sections([
            local, remote, task("old", phase: .attention, profile: nil, current: false),
            task("review", phase: .pending, profile: nil), task("done", phase: .finished, profile: nil),
        ])
        #expect(groups[.inProgress]?.map(\.presentationID) == [local.presentationID, remote.presentationID])
        #expect(groups[.attention] == nil)
        #expect(groups[.review]?.first?.id == "review")
        #expect(groups[.finished]?.first?.id == "done")
    }

    @Test func quotaKeepsTheLimitingWindowAndSkipsUnknownReadings() {
        func snapshot(_ name: String, _ values: [Double?]) -> ProviderQuotaSnapshot {
            ProviderQuotaSnapshot(
                provider: name, displayName: name, model: nil, updatedAt: .now,
                windows: values.enumerated().map { index, percent in
                    ProviderQuotaWindow(
                        id: String(index), label: "Window \(index)", remainingPercent: percent,
                        remainingDisplay: nil, limitDisplay: nil, resetsAt: nil, resetsDisplay: "Later")
                }, safeDetail: nil)
        }
        typealias Summary = EdgeIslandStatusStrip.QuotaSummary
        #expect(Summary.lowest(in: [snapshot("a", [nil, .nan])]) == nil)
        let value = Summary.lowest(in: [snapshot("a", [45]), snapshot("b", [90, 0])])
        #expect(value == Summary(provider: "b", window: "Window 1", percent: 0, reset: "Later"))
        #expect(Summary.lowest(in: [snapshot("a", [120])])?.percent == 100)
    }

    @Test func showsEachWorkingBotOnceAndSkipsStaleOrIdleRows() {
        let bots = [bot("pilot", isDefault: true), bot("kite")]
        let crew = EdgeIslandStatusStrip.crew(
            [
                task("a", phase: .working, profile: "kite"),
                task("b", phase: .working, profile: "kite"),
                task("c", phase: .finished, profile: "pilot"),
                task("d", phase: .working, profile: "pilot", current: false),
                task("e", phase: .working, profile: "unknown"),
                task("f", phase: .working, profile: "pilot"),
            ], bots: bots)
        #expect(crew.map(\.bot.id) == ["kite", "pilot"])
        #expect(crew.map(\.task.id) == ["a", "f"])
    }
}
