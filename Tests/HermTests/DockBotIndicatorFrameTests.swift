import AppKit
import Foundation
import SwiftUI
import Testing

@testable import Herm

struct DockBotIndicatorFrameTests {
    @Test func liveDispatchTicksOnlyWhenTheFaceChanges() {
        let appearances: [BotAppearance?] = [.herm, .puff, .scout, nil]
        for mood in BotMood.allCases {
            for appearance in appearances {
                let idle = mood == .idle && appearance?.idle == true
                let frame = DockBotIndicatorFrame(date: Date(timeIntervalSinceReferenceDate: 123), moves: true)
                let pose = frame.face(id: "worker", busy: mood.moves, idle: idle)
                #expect(
                    BotAvatarPresentation.needsFaceClock(mood, animated: true, appearance: appearance)
                        == (pose.t != BotFacePose.rest.t))
                #expect(!BotAvatarPresentation.needsFaceClock(mood, animated: false, appearance: appearance))
            }
        }
    }

    @Test func sameDateIsDeterministicAndMembersAreSeeded() {
        let frame = DockBotIndicatorFrame(date: Date(timeIntervalSinceReferenceDate: 123.25), moves: true)
        let first = frame.face(id: "alpha", busy: true)
        let again = frame.face(id: "alpha", busy: true)
        let other = frame.face(id: "beta", busy: true)
        #expect(first.t == again.t)
        #expect(first.look == again.look)
        #expect(first.blink == again.blink)
        #expect(first.t != other.t)
    }

    @Test func busyGazeCrossesCenterWithoutJumpingBetweenFrames() {
        let center = Double.pi / 2.4
        let before = BotFacePose.at(center - 1.0 / 30, busy: true).look.width
        let after = BotFacePose.at(center + 1.0 / 30, busy: true).look.width
        #expect(before > 0 && after < 0)
        #expect(before - after < 0.01)
    }

    @Test func disabledMotionIsStaticAcrossDates() {
        for date in [Date(timeIntervalSinceReferenceDate: 0), Date(timeIntervalSinceReferenceDate: 456.7)] {
            let frame = DockBotIndicatorFrame(date: date, moves: false)
            let pose = frame.face(id: "alpha", busy: true)
            #expect(pose.t == BotFacePose.rest.t)
            #expect(pose.look == BotFacePose.rest.look)
            #expect(pose.bob == 0)
            #expect(pose.blink == 1)
            #expect(DockBotHuddleLayout(partnerCount: 4, leadDone: false).turn(at: frame).active == -1)
        }
    }

    @Test func standaloneStaticRequestsDoNotAnimateUnderExternalClock() {
        let frame = DockBotIndicatorFrame(date: Date(timeIntervalSinceReferenceDate: 123), moves: true)
        #expect(frame.face(id: "alpha", busy: false).t == 0)
        #expect(frame.face(id: "alpha", busy: true, animated: false).t == 0)
    }

    @Test func huddleMembershipPreservesLeadSlotAndFinishedLeadOrder() {
        for count in [0, 1, 8] {
            let active = DockBotHuddleLayout(partnerCount: count, leadDone: false)
            let done = DockBotHuddleLayout(partnerCount: count, leadDone: true)
            #expect(active.centers.first == 28)
            #expect(active.centers == done.centers)
            #expect(active.centers.count == count + 1)
            #expect(active.rotation == Array(0...count))
            #expect(done.rotation == Array(0..<count).map { $0 + 1 })
            for tick in 0..<20 {
                let frame = DockBotIndicatorFrame(
                    date: Date(timeIntervalSinceReferenceDate: Double(tick) * DockBotHuddleLayout.turnLength),
                    moves: true)
                let turn = done.turn(at: frame)
                if count == 0 {
                    #expect(turn.active == -1)
                } else {
                    #expect((1...count).contains(turn.active))
                    #expect((1...count).contains(turn.next))
                }
            }
        }
    }

    // Clock ownership and compositing are structural contracts, not timing benchmarks.
    @Test func workingAvatarDelegatesMotionToTheRenderLayer() throws {
        let source = try sourceFile("Sources/Herm/Bots/BotAvatar.swift")
        let working = try #require(source.components(separatedBy: "struct BotWorkingAvatarView: View {").last)
            .components(separatedBy: "/// Idle motion")[0]
        #expect(!working.contains("TimelineView("))
        #expect(!working.contains("DockBotFrameClock"))
        #expect(working.contains("BotWorkingAvatarLayer"))
    }

    @Test func theWorkspaceCrewUsesCompositedMotionWithoutAClockPerFace() throws {
        let source = try sourceFile("Sources/Herm/EdgeDock/EdgeTopIsland.swift")
        let crew = try #require(source.components(separatedBy: "private func crewStack(").last)
            .components(separatedBy: "private func chip(")[0]
        #expect(crew.contains("BotNotchFaceMotion"))
        #expect(crew.contains("animated: false"))
        #expect(!crew.contains("dockBotIndicatorLive"))
    }

    @Test func greetingAndNotchUseTheSameUprightTurn() {
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let greeting = BotTurn(start: start, repeats: false)
        let lead = BotTurn(start: start, repeats: true)
        for tick in 0...60 {
            let date = start.addingTimeInterval(BotTurn.duration * Double(tick) / 60)
            #expect(greeting.angle(at: date) == lead.angle(at: date))
        }
        let middle = start.addingTimeInterval(BotTurn.duration / 2)
        let back = BotTurnProjection(angle: lead.angle(at: middle))
        #expect(back.visibility == 0 && back.width == 1)
        let right = BotTurnProjection(angle: .pi / 2)
        let left = BotTurnProjection(angle: .pi * 1.5)
        #expect(right.offset > 0 && left.offset < 0 && right.width == left.width)
        #expect(right.width >= 0.8 && right.compression > 0)
        let next = middle.addingTimeInterval(BotTurn.interval)
        #expect(greeting.angle(at: next) == 0)
        #expect(abs(lead.angle(at: next) - .pi) < 0.0001)
    }

    @Test func stillFacesSkipQuietFramesBetweenTurns() throws {
        let start = Date(timeIntervalSinceReferenceDate: 100)
        for repeats in [true, false] {
            let turn = BotTurn(start: start, repeats: repeats)
            #expect(turn.nextFrame(after: start.addingTimeInterval(-2)) == start)
            let last = try #require(turn.nextFrame(after: start.addingTimeInterval(BotTurn.duration - 0.001)))
            #expect(turn.angle(at: last) == 0)
            if repeats {
                let next = try #require(turn.nextFrame(after: last))
                #expect(next.timeIntervalSince(start) >= BotTurn.interval)
            } else {
                #expect(turn.nextFrame(after: last) == nil)
            }
        }
    }

    @MainActor @Test func workingNotchFacesTakeTurns() throws {
        let hosts = (0..<3).map { _ in BotNotchFaceMotion.Host(size: 22) }
        let starts = try hosts.enumerated().map { index, host in
            host.apply(.working, cue: 0, turnSlot: index)
            return try #require(host.turn).start
        }
        #expect(starts[0].timeIntervalSinceNow <= BotWorkingPose.stridePeriod)
        for (first, next) in zip(starts, starts.dropFirst()) {
            #expect(next.timeIntervalSince(first) > BotTurn.duration)
        }
        #expect(starts[2].timeIntervalSince(starts[0]) + BotTurn.duration < BotTurn.interval)
    }

    @MainActor @Test func mountedGreetingAndNotchFinishFacingForward() async throws {
        _ = NSApplication.shared
        let suite = "DockBotIndicatorFrameTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let appearances = BotAppearanceStore(defaults: defaults)
        appearances.standard = .herm  // Only Wave does a full turn.
        let previous = DockThemeRuntime.current
        DockThemeRuntime.current = .glass
        defer { DockThemeRuntime.current = previous }

        var samples = [[Double](), [Double](), [Double]()]
        func probe(_ index: Int) -> some View {
            BotMotion(id: "sample", animated: index == 2, busy: index == 2) { _, angle in
                Color.primary.frame(width: 22, height: 22).opacity(0.2 + angle / 10)
                    .onChange(of: angle, initial: true) { _, value in samples[index].append(value) }
            }
        }
        func root(hovered: Bool) -> some View {
            HStack {
                probe(0).modifier(BotGreeting(eligible: true, hovered: hovered, id: "sample"))
                ForEach(1...2, id: \.self) { index in
                    BotNotchFaceMotion(
                        face: AnyView(probe(index)), size: 22, mood: .tool, cue: 0, turnSlot: 0,
                        appearanceStore: appearances
                    )
                    .frame(width: 22, height: 22)
                }
            }
            .environment(\.dockHostVisible, true)
        }
        let host = NSHostingView(rootView: root(hovered: true))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 44),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let finish = Date.now.addingTimeInterval(BotWorkingPose.stridePeriod + BotTurn.duration + 0.8)
        var leftDuringTurn = false
        while Date.now < finish {
            if !leftDuringTurn, let angle = samples[0].last, angle > .pi / 2 && angle < .pi {
                leftDuringTurn = true
                host.rootView = root(hovered: false)
            }
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        for (index, frames) in samples.enumerated() {
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                #expect(frames.allSatisfy { $0 == 0 })
                continue
            }
            if index == 0 { #expect(leftDuringTurn) }
            #expect(frames.contains { $0 > .pi * 1.75 }, "Missing return on face \(index)")
            #expect(frames.last == 0, "Face \(index) must finish forward")
        }
    }

    @MainActor @Test func notchLeadTurnsInsideOneSlotAndYieldsToStatus() throws {
        let host = BotNotchFaceMotion.Host(size: 22)
        let layer = try #require(host.face.layer)
        let key = "bot.statusMotion"
        host.apply(.working, cue: 0, turnSlot: 0)
        let loop = try #require(layer.animation(forKey: key) as? CAKeyframeAnimation)
        let frames = try #require(loop.values as? [NSValue])
        let times = try #require(loop.keyTimes?.map(\.doubleValue))
        #expect(loop.duration == 6 * BotWorkingPose.stridePeriod)
        #expect(times.count == frames.count && times.first == 0 && times.last == 1)
        #expect(zip(times, times.dropFirst()).allSatisfy { $0 < $1 })
        #expect(frames.first == frames.last)
        #expect(frames.allSatisfy { $0.caTransform3DValue.m11 > 0 && $0.caTransform3DValue.m22 > 0 })
        let turn = try #require(host.turn)
        host.apply(.working, cue: 1, turnSlot: 0)
        #expect(host.turn == turn)
        for frame in frames {
            let transform = frame.caTransform3DValue
            #expect(22 * (abs(transform.m11) + abs(transform.m21)) <= 27)
        }
        host.apply(.working, cue: 0, turnSlot: nil)
        #expect(host.turn == nil)
        #expect(layer.animation(forKey: key)?.duration == BotWorkingPose.stridePeriod)
        host.apply(.working, cue: 0, turnSlot: 0)
        host.apply(.blocked, cue: 0, turnSlot: 0)
        #expect(host.turn == nil)
        #expect(layer.animation(forKey: key)?.duration == BotStatusMotion.blockedShakePeriod)
        host.apply(.resting, cue: 0)
        #expect(layer.animation(forKey: key) == nil)
    }

    @MainActor @Test func nativeWorkingPoseLoopsAndReactsOnlyToNewActivity() throws {
        let host = BotNotchFaceMotion.Host(size: 40)
        let layer = try #require(host.face.layer)
        let one = BotChatActivity(steps: [.init(id: "one", icon: .terminal)])
        let two = BotChatActivity(steps: [.init(id: "two", icon: .magnifyingGlass)])
        host.applyWorking(enabled: true, activity: one, id: "lead")
        #expect(layer.animation(forKey: "bot.statusMotion")?.repeatCount == .infinity)
        host.applyWorking(enabled: true, activity: one, id: "lead")
        #expect(layer.animation(forKey: "bot.activityReaction") == nil)
        host.applyWorking(enabled: true, activity: two, id: "lead")
        #expect(layer.animation(forKey: "bot.activityReaction")?.repeatCount == 0)
        #expect(layer.animation(forKey: "bot.statusMotion")?.repeatCount == .infinity)
        host.applyWorking(enabled: false, activity: two, id: "lead")
        #expect(layer.animation(forKey: "bot.statusMotion") == nil)
        #expect(layer.animation(forKey: "bot.activityReaction") == nil)
    }

    @MainActor @Test func huddleKeepsItsNativeLeadWhenPartnersJoinAndLeave() async throws {
        _ = NSApplication.shared
        func bot(_ id: String) -> BotSummary {
            BotSummary(
                id: id, name: id, title: nil, description: nil, model: nil,
                isActive: true, chat: nil, avatarURL: nil, preview: nil, lastActive: nil,
                isHidden: false, hasAvatar: false, isDefault: false)
        }
        let lead = bot("lead")
        func huddle(_ partners: [BotSummary]) -> some View {
            BotHuddle(lead: lead, partners: partners, leadActivity: BotChatActivity(mood: .thinking))
                .environment(\.dockBotIndicatorLive, true)
        }
        func leadView(in view: NSView) -> BotNotchFaceMotion.Host? {
            (view as? BotNotchFaceMotion.Host) ?? view.subviews.lazy.compactMap(leadView(in:)).first
        }
        let host = DockWindowHostingView(rootView: huddle([]))
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 180),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        func settle() async throws {
            for _ in 0..<5 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try await settle()
        let initial = try #require(leadView(in: host))
        for partners in [[bot("partner")], []] {
            host.rootView = huddle(partners)
            try await settle()
            #expect(leadView(in: host) === initial)
        }
    }

    @Test func liveTextDoesNotCreateMaskedAnimationLayers() throws {
        let source = try sourceFile("Sources/Herm/Conversation/ConversationComponents.swift")
        #expect(!source.contains(".mask(content)"))
        #expect(!source.contains(".modifier(RunningShimmer())"))
    }

    private func sourceFile(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func thoughtBubblePopsTypesAndBursts() {
        #expect(ThoughtBubbleTiming.scale(0.02) == 0)
        #expect(ThoughtBubbleTiming.scale(0.5) == 1)
        #expect(ThoughtBubbleTiming.scale(0.95) == 0)
        #expect(ThoughtBubbleTiming.typed("Running swift build", phase: 0.1) == "R")
        #expect(ThoughtBubbleTiming.typed("Running swift build", phase: 0.8) == "Running swift build")
        #expect(ThoughtBubbleTiming.typed(nil, phase: 0.5).count == 3)
        #expect(ThoughtBubbleTiming.short("Running a command · git status") == "Running a command")
    }
}
