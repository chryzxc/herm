import SwiftUI

/// The first six values also identify the existing completion and notch poses.
enum BotGesture: Int, CaseIterable {
    case reachLeft, sway, reachRight, doubleNod, peek, skip
    case scan, type, gather, ponder, wave

    static func hover(for mood: BotMood) -> Self? {
        switch mood {
        case .happy, .idle: .wave
        case .thinking, .clarify, .listening: .ponder
        case .tool, .queued, .subagent: .peek
        case .approval, .replying: .doubleNod
        case .compressing: .gather
        case .handoff: .reachRight
        case .done: .skip
        case .failed, .stopped: .sway
        case .sleepy, .offline: nil
        }
    }

    /// A second beat between strides. Keep a profile's mannerisms across surfaces.
    static func beat(for mood: BotMood, id: String) -> Self? {
        switch mood {
        case .thinking: .ponder
        case .tool: BotAvatarPresentation.seed(for: id).isMultiple(of: 2) ? .type : .scan
        case .replying: .doubleNod
        case .handoff: .reachRight
        case .subagent: .peek
        case .compressing: .gather
        default: nil
        }
    }
}

/// Only the identity and state of a step affect motion. Output chunks and elapsed time don't replay it.
struct BotChatActivity: Equatable {
    struct Step: Hashable {
        let id: String
        let icon: Ph
        var isComplete = false

        func gesture(alternate: Bool) -> BotGesture {
            if isComplete { return alternate ? .doubleNod : .skip }
            switch icon {
            case .magnifyingGlass, .globe, .fileText, .image: return alternate ? .peek : .scan
            case .pencilSimple, .terminal, .listChecks: return alternate ? .doubleNod : .type
            case .wrench: return alternate ? .sway : .type
            case .brain: return .ponder
            case .arrowsInSimple: return .gather
            case .usersThree: return alternate ? .reachLeft : .reachRight
            case .chatCircleDots: return .doubleNod
            default: return alternate ? .sway : .wave
            }
        }
    }

    var mood: BotMood = .tool
    var steps: [Step] = []

    func workingBeat(id: String) -> BotGesture? {
        if mood == .tool, let step = steps.last(where: { !$0.isComplete }) {
            switch step.icon {
            case .magnifyingGlass, .globe, .fileText, .image: return .scan
            case .pencilSimple, .terminal, .listChecks: return .type
            default: break
            }
        }
        return BotGesture.beat(for: mood, id: id)
    }

    /// Concurrent calls can finish out of order. Prefer a newly started step when both arrive together.
    func change(since previous: Self) -> Step? {
        guard BotStatusMotion(mood: mood) == .working, steps != previous.steps else { return nil }
        let existing = Set(previous.steps)
        return steps.last { !$0.isComplete && !existing.contains($0) } ?? steps.last { !existing.contains($0) }
    }
}

/// A short acknowledgment on the fixed hit area. The underlying activity never pauses or changes mood.
struct BotHoverReaction: ViewModifier {
    let id: String
    let size: CGFloat
    let mood: BotMood
    let enabled: Bool
    let intensity: BotAppearance.Motion
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dockHostVisible) private var visible
    @Environment(\.dockHostResizing) private var resizing
    let hovered: Bool
    @State private var trigger = 0
    @State private var gesture = BotGesture.wave
    @State private var mirror = false
    @State private var hoverMood = BotMood.idle

    func body(content: Content) -> some View {
        let active = enabled && isEnabled && visible && !resizing && DockMotion.isEnabled(reduceMotion: reduceMotion)
        let showsGesture = active && BotGesture.hover(for: mood) != nil
        let gesture = gesture
        let mirror = mirror
        content
            .keyframeAnimator(initialValue: 0.0, trigger: trigger) { artwork, elapsed in
                var pose = BotWorkingPose.reaction(at: elapsed, variation: gesture.rawValue)
                if mirror {
                    pose.reach *= -1
                    pose.rotation *= -1
                }
                return (showsGesture ? pose : .rest).adjusted(intensity).applied(to: artwork, size: size)
            } keyframes: { _ in
                MoveKeyframe(0)
                LinearKeyframe(BotWorkingPose.reactionDuration, duration: 0.82)
            }
            .overlay {
                if active && hovered {
                    Color.clear.allowsHitTesting(false)
                        // Consult the latest status without replaying on every change under a still pointer.
                        .onChange(of: mood, initial: true) { _, value in hoverMood = value }
                        .task(id: id) {
                            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                            guard let response = BotGesture.hover(for: hoverMood) else { return }
                            self.gesture = response
                            self.mirror = (BotAvatarPresentation.seed(for: id) &+ UInt64(trigger)).isMultiple(of: 2)
                            trigger += 1
                        }
                }
            }
    }
}
