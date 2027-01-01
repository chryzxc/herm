import SwiftUI

/// The one status choreography every Bot surface shares, so a Bot doing the
/// same thing moves the same way in the notch, the chat, the quick preview and
/// the sidebar. Working runs the chat's reach-tilt-hop loop, waiting on you
/// shakes at the top of every 2s beat, and finishing hops once.
enum BotStatusMotion: Equatable {
    case working, blocked, finished, resting

    init(mood: BotMood) {
        switch mood {
        case .thinking, .tool, .replying, .handoff, .subagent, .compressing: self = .working
        case .approval, .clarify: self = .blocked
        case .done: self = .finished
        default: self = .resting
        }
    }

    /// Moves on the clock; finished moves only during its hop, except on a
    /// status carrier (`live`), where an unopened result keeps nudging.
    func loops(live: Bool = false) -> Bool { self == .working || self == .blocked || (live && self == .finished) }

    /// How often a live finished Bot re-hops while its result waits unopened.
    static let finishedNudgePeriod: TimeInterval = 6
    static let blockedShakePeriod: TimeInterval = 2
    static let blockedShakeDuration: TimeInterval = 0.5

    /// The pose `t` seconds into this state. A finished hop in flight wins.
    func pose(at t: TimeInterval, hopAge: TimeInterval? = nil, variation: Int = 0, live: Bool = false)
        -> BotWorkingPose
    {
        if let hopAge, hopAge >= 0, hopAge < BotWorkingPose.reactionDuration {
            return .reaction(at: hopAge, variation: variation)
        }
        if live, self == .finished {
            let cycle = max(0, t).truncatingRemainder(dividingBy: Self.finishedNudgePeriod)
            return cycle < BotWorkingPose.reactionDuration ? .reaction(at: cycle, variation: variation) : .rest
        }
        switch self {
        case .working:
            return .at(t)
        case .blocked:
            // A quick head shake at the top of each 2s beat, then still.
            let beat = max(0, t).truncatingRemainder(dividingBy: Self.blockedShakePeriod)
            let phase = min(beat / Self.blockedShakeDuration, 1)
            let shake = sin(phase * 4 * .pi) * sin(phase * .pi) * (1 - phase) * 8
            return BotWorkingPose(rotation: shake)
        case .finished, .resting:
            return .rest
        }
    }
}

/// The notch's face: the shared status motion plus a turn that crews take one after another.
struct BotNotchFaceMotion: View {
    let face: AnyView
    let size: CGFloat
    let mood: BotMood
    let cue: Int
    let turnSlot: Int?
    var profileID: String?
    @ObservedObject var appearanceStore = BotAppearanceStore.shared

    var body: some View {
        let appearance = appearanceStore.appearance(for: profileID)
        BotFaceHost(size: size) { view, environment in
            let reduceMotion = environment.accessibilityReduceMotion
            let turns = appearance.spins && DockMotion.isEnabled(reduceMotion: reduceMotion)
            view.apply(
                environment.dockHostVisible && !reduceMotion ? BotStatusMotion(mood: mood) : .resting,
                cue: cue, turnSlot: turns ? turnSlot : nil, intensity: appearance.motion,
                accent: profileID.flatMap { BotGesture.beat(for: mood, id: $0) })
        } face: {
            face
        }
    }
}

struct BotWorkingAvatarLayer: View {
    let avatar: BotAvatarView
    let size: CGFloat
    let activity: BotChatActivity
    let engaged: Bool
    @ObservedObject private var appearanceStore = BotAppearanceStore.shared

    var body: some View {
        let intensity = appearanceStore.appearance(for: avatar.bot.id).motion
        BotFaceHost(size: size) { view, _ in
            view.applyWorking(enabled: engaged, activity: activity, id: avatar.bot.id, intensity: intensity)
        } face: {
            avatar
        }
    }
}

extension BotWorkingPose {
    /// Keep even expressive reactions inside the reserved slot and never amplify squash.
    func adjusted(_ intensity: BotAppearance.Motion) -> Self {
        var pose = self
        pose.reach *= intensity.amplitude
        pose.rotation *= intensity.amplitude
        pose.lift = min(1, lift * intensity.amplitude)
        return pose
    }

    /// The single mapping from a pose to the avatar's transform.
    func applied<Content: View>(to content: Content, size: CGFloat) -> some View {
        content
            .scaleEffect(x: scaleX, y: scaleY)
            .rotationEffect(.degrees(rotation))
            .offset(x: size * reach, y: -size * 0.2 * lift)
    }
}

extension View {
    func botStatusMotion(
        _ motion: BotStatusMotion, size: CGFloat, live: Bool = false, profileID: String? = nil, mood: BotMood = .tool,
        beatID: String? = nil
    )
        -> some View
    {
        modifier(
            BotStatusMotionModifier(
                motion: motion, size: size, live: live, profileID: profileID, mood: mood, beatID: beatID ?? profileID))
    }
}

private struct BotStatusMotionModifier: ViewModifier {
    let motion: BotStatusMotion
    let size: CGFloat
    let live: Bool
    let profileID: String?
    let mood: BotMood
    let beatID: String?
    @ObservedObject private var appearanceStore = BotAppearanceStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dockHostVisible) private var hostVisible
    @State private var hopAt: Date?

    private var moves: Bool {
        hostVisible && !reduceMotion
    }

    func body(content: Content) -> some View {
        let intensity = appearanceStore.appearance(for: profileID).motion
        Group {
            if motion.loops(live: live) {
                BotFaceHost(size: size) { view, _ in
                    view.apply(
                        moves ? motion : .resting, cue: 0, intensity: intensity,
                        accent: beatID.flatMap { BotGesture.beat(for: mood, id: $0) })
                } face: {
                    content
                }
            } else if let hopAt, moves {
                BotFaceHost(size: size) {
                    DockMotionTimeline(rate: 30) { context in
                        BotWorkingPose.reaction(at: context.date.timeIntervalSince(hopAt), variation: 0)
                            .adjusted(intensity).applied(to: content, size: size)
                    }
                }
            } else {
                content
            }
        }
        .onChange(of: motion) { old, new in
            if new == .finished, old != .finished, !live { hop() }
        }
        .onChange(of: moves) { _, moving in
            // Never replay a stale hop when motion resumes.
            if !moving { hopAt = nil }
        }
    }

    private func hop() {
        guard moves else { return }
        let now = Date()
        hopAt = now
        DispatchQueue.main.asyncAfter(deadline: .now() + BotWorkingPose.reactionDuration) {
            if hopAt == now { hopAt = nil }
        }
    }
}
