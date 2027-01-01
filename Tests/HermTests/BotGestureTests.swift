import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct BotGestureTests {
    private func step(_ name: String, done: Bool = false) -> ActiveToolCall {
        ActiveToolCall(
            id: name, name: name, input: "", context: "", startedAt: .distantPast,
            result: nil, isComplete: done)
    }

    @Test func runningFaceFollowsThisTurnAndKeepsRequestsVisible() {
        func mood(_ steps: [ActiveToolCall], override: BotMood? = nil) -> BotMood {
            SignalTrace.botActivity(steps, override: override, phase: .responding).mood
        }
        #expect(SignalTrace.botActivity([], override: nil, phase: .thinking).mood == .thinking)
        #expect(mood([step(ActiveToolCall.thinkingName)]) == .thinking)
        #expect(mood([step("search"), step("terminal", done: true)]) == .tool)
        #expect(mood([step("search", done: true)]) == .replying)
        #expect(mood([step("delegate_task")]) == .subagent)
        #expect(mood([step(ActiveToolCall.compactionName)]) == .compressing)
        for ask in [BotMood.approval, .clarify, .compressing] {
            #expect(mood([step("terminal")], override: ask) == ask)
        }
        let working = TurnActivityView(activity: [], runningSince: .distantPast, duration: nil)
        var changed = working
        changed.streamingPhase = .responding
        #expect(changed != working)
        changed = working
        changed.streamingMood = .approval
        #expect(changed != working)
        changed = working
        changed.crewMoods = ["partner": .clarify]
        #expect(changed != working)
    }

    @Test func newWorkAndOutOfOrderResultsAnimateOnlyTheAffectedStep() throws {
        func activity(_ steps: [ActiveToolCall]) -> BotChatActivity {
            SignalTrace.botActivity(steps, override: nil, phase: .thinking)
        }
        let lookup = activity([step("search")])
        let writing = activity([step("search"), step("edit_file")])
        #expect(lookup.workingBeat(id: "sample") == .scan)
        #expect(writing.workingBeat(id: "sample") == .type)
        #expect(lookup.change(since: .init())?.gesture(alternate: false) == .scan)
        #expect(writing.change(since: lookup)?.gesture(alternate: false) == .type)
        let completed = activity([step("search", done: true), step("edit_file")])
        let reaction = try #require(completed.change(since: writing))
        #expect(reaction.icon == .magnifyingGlass)
        #expect(reaction.gesture(alternate: false) == .skip)
        #expect(reaction.gesture(alternate: true) == .doubleNod)
        var updates = step("edit_file")
        updates.result = "partial"
        #expect(activity([step("search", done: true), updates]).change(since: completed) == nil)
        #expect(activity([]).change(since: writing) == nil)
        #expect(activity([step("edit_file"), step("search")]).change(since: writing) == nil)
        #expect(activity([step("edit_file")]).change(since: writing) == nil)
        let simultaneous = activity([step("terminal"), step("search", done: true)])
        #expect(simultaneous.change(since: lookup)?.icon == .terminal)
        #expect(BotChatActivity(mood: .approval, steps: writing.steps).change(since: lookup) == nil)
    }

    @Test func interruptedLayerEasesOutTheVisibleTransform() {
        let start = CATransform3DMakeTranslation(4, 8, 0)
        let end = CATransform3DIdentity
        let early = BotFaceHostView.blend(start, into: end, phase: 0.1)
        #expect(early.m41 > 3.8 && early.m42 > 7.6)
        let middle = BotFaceHostView.blend(start, into: end, phase: 0.5)
        #expect(middle.m41 == 2 && middle.m42 == 4)
        #expect(CATransform3DIsIdentity(BotFaceHostView.blend(start, into: end, phase: 1)))
    }

    @Test func appearanceAndChatKeepTheirSlotsWhenMotionIsPaused() async throws {
        let bot = BotSummary(
            id: "sample", name: "Sample", title: nil, description: nil, model: nil, isActive: true, chat: nil,
            avatarURL: nil, preview: nil, lastActive: nil, isHidden: false, hasAvatar: false, isDefault: false)
        let moods: [BotMood] = [.thinking, .tool, .replying, .approval, .clarify, .compressing]
        func preview(visible: Bool) -> some View {
            VStack(spacing: 12) {
                BotAppearanceSettings()
                HStack(spacing: 12) {
                    ForEach(moods, id: \.self) { mood in
                        BotWorkingAvatarView(bot: bot, imageData: nil, activity: .init(mood: mood))
                            .frame(width: 56, height: 56)
                    }
                }
            }
            .frame(width: 440)
            .padding(20)
            .background(Color.dockCanvas)
            .dockThemedRoot()
            .environment(\.dockHostVisible, visible)
        }
        let host = NSHostingView(rootView: preview(visible: true))
        let size = host.fittingSize
        // One preset strip, the working avatars, stack spacing and outer padding.
        let minimumHeight: CGFloat = 88 + 56 + 12 + 40
        #expect(size.width == 480)
        #expect((minimumHeight...minimumHeight + 16).contains(size.height))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func faces(in view: NSView) -> [BotFaceHostView] {
            if let face = view as? BotFaceHostView { return [face] }
            return view.subviews.flatMap { faces(in: $0) }
        }
        // The preset strip above has a moving face of its own while visible.
        func working() -> [BotFaceHostView] { faces(in: host).suffix(moods.count) }
        if let directory = ProcessInfo.processInfo.environment["HERM_BOT_SNAPSHOT_DIR"] {
            window.orderBack(nil)
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .milliseconds(350))
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("bot-gestures.png"))
        }
        host.layoutSubtreeIfNeeded()
        let original = working().map(\.frame.size)
        try #require(original.count == moods.count)
        host.rootView = preview(visible: false)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(60))
        #expect(working().map(\.frame.size) == original)
        #expect(working().allSatisfy { $0.face.layer?.animation(forKey: "bot.statusMotion") == nil })
    }

    @Test func hoverAcknowledgmentsAndWorkingBeatsAreStatusSpecific() {
        #expect(BotGesture.hover(for: .offline) == nil)
        #expect(BotGesture.hover(for: .sleepy) == nil)
        #expect(BotGesture.hover(for: .approval) != BotGesture.hover(for: .clarify))
        #expect(BotGesture.hover(for: .tool) != BotGesture.hover(for: .replying))
        #expect(BotGesture.hover(for: .done) != BotGesture.hover(for: .failed))
        #expect(BotGesture.beat(for: .compressing, id: "sample") == .gather)
        #expect(BotGesture.beat(for: .thinking, id: "sample") == .ponder)
        #expect(BotGesture.beat(for: .tool, id: "sample") == BotGesture.beat(for: .tool, id: " SAMPLE "))
        #expect(BotGesture.beat(for: .tool, id: "worker1") != BotGesture.beat(for: .tool, id: "worker2"))
    }

    @Test func activityPausesForRequestsAndNeverReplaysWhileResuming() throws {
        let host = BotFaceHostView(size: 40)
        let layer = try #require(host.face.layer)
        let running = BotChatActivity(mood: .thinking)
        host.applyWorking(enabled: true, activity: running, id: "sample")
        let loop = try #require(layer.animation(forKey: "bot.statusMotion") as? CAKeyframeAnimation)
        #expect(loop.duration == 2 * BotWorkingPose.stridePeriod)
        let poses = try #require(loop.values as? [NSValue])
        #expect(poses.first == poses.last)
        #expect(poses[15] != poses[(poses.count - 1) / 2 + 15])
        host.applyWorking(enabled: true, activity: .init(mood: .clarify), id: "sample")
        #expect(layer.animation(forKey: "bot.statusMotion")?.duration == BotStatusMotion.blockedShakePeriod)
        let next = BotChatActivity(steps: [.init(id: "step", icon: .terminal)])
        host.applyWorking(enabled: false, activity: next, id: "sample")
        #expect(layer.animationKeys()?.isEmpty != false)
        host.applyWorking(enabled: true, activity: next, id: "sample")
        #expect(layer.animation(forKey: "bot.activityReaction") == nil)
    }

    @Test func appearanceChoicesSurviveRetiredGestureSwitches() throws {
        let suite = "BotGestureTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let json = """
            {"standard":"puff","activityGestures":false,"hoverGestures":false,
             "overrides":{"sample":"\(BotAppearance.scout.rawValue)"}}
            """
        let data = Data(json.utf8)
        defaults.set(data, forKey: "herm.botAppearance")
        let store = BotAppearanceStore(defaults: defaults)
        #expect(store.standard == .puff && store["sample"] == .scout)
        store.standard = .herm
        let saved = BotAppearanceStore(defaults: defaults)
        #expect(saved.standard == .herm && saved["sample"] == .scout)
    }
}
