import AppKit
import SwiftUI

extension EnvironmentValues {
    /// True inside a `BotFaceHost`, where a face may tick without a host of its own.
    @Entry var botFaceIsHosted = false
}

/// The one way to show a Bot that moves. Every surface goes through here, so how a face is
/// hosted, sized and kept away from its window changes in this file only.
///
/// The face ticks in its own hosting view, so a frame never updates the surrounding window's
/// views. AppKit still reports each tick as a constraint change; an overlay never contributes
/// to its parent's size, so the window is not measured again either.
struct BotFaceHost<Face: View>: View {
    /// nil fills the size the parent gives.
    private let size: CGSize?
    private let isInteractive: Bool
    private let motion: (BotFaceHostView, EnvironmentValues) -> Void
    private let face: Face

    /// `motion` sets the whole-face animation, which runs in the render server.
    init(
        size: CGFloat, motion: @escaping (BotFaceHostView, EnvironmentValues) -> Void = { _, _ in },
        @ViewBuilder face: () -> Face
    ) {
        self.init(size: CGSize(width: size, height: size), motion: motion, face: face)
    }

    /// `isInteractive` lets content inside receive the pointer. Leave it off inside a button.
    init(
        size: CGSize?, isInteractive: Bool = false,
        motion: @escaping (BotFaceHostView, EnvironmentValues) -> Void = { _, _ in }, @ViewBuilder face: () -> Face
    ) {
        self.size = size
        self.isInteractive = isInteractive
        self.motion = motion
        self.face = face()
    }

    var body: some View {
        Color.clear
            .frame(width: size?.width, height: size?.height)
            .overlay {
                BotFaceSlot(size: size?.width ?? 0, isInteractive: isInteractive, motion: motion, face: face)
                    .id(size?.width)
            }
    }
}

/// A face's own expression clock. Ticks in place inside a host, and brings a host anywhere else.
struct BotFaceTimeline<Face: View>: View {
    let size: CGFloat
    let rate: Int
    @ViewBuilder let face: (DockMotionContext) -> Face
    @Environment(\.botFaceIsHosted) private var isHosted

    var body: some View {
        let timeline = DockMotionTimeline(rate: rate, content: face)
        if isHosted {
            timeline
        } else {
            BotFaceHost(size: size) { timeline.frame(width: size, height: size) }
        }
    }
}

private struct BotFaceSlot<Face: View>: NSViewRepresentable {
    let size: CGFloat
    let isInteractive: Bool
    let motion: (BotFaceHostView, EnvironmentValues) -> Void
    let face: Face

    func makeNSView(context: Context) -> BotFaceHostView { .init(size: size, isInteractive: isInteractive) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: BotFaceHostView, context: Context) -> CGSize? {
        DockLayerMotion.proposedSize(proposal)
    }

    func updateNSView(_ view: BotFaceHostView, context: Context) {
        let environment = context.environment
        motion(view, environment)
        // A turn belongs to the host that schedules it; otherwise the surrounding one applies.
        view.face.rootView = AnyView(
            face.environment(\.botTurn, view.turn ?? environment.botTurn)
                .environment(\.dockBotIndicatorFrame, nil)
                .environment(\.botFaceIsHosted, true)
                .environment(\.self, environment))
    }

    static func dismantleNSView(_ view: BotFaceHostView, coordinator: ()) { view.apply(.resting, cue: 0) }
}

/// The native slot a face ticks in. Whole-face reach, shake and hops are Core Animation on `face`.
final class BotFaceHostView: NSView {
    let face = NSHostingView(rootView: AnyView(EmptyView()))
    private let size: CGFloat
    private let isInteractive: Bool
    private var motion = BotStatusMotion.resting
    private var cue = 0
    private(set) var turn: BotTurn?
    private var turnBeat: Int?
    private var intensity = BotAppearance.Motion.normal
    private var accent: BotGesture?
    private var activity: BotChatActivity?
    private var alternate = false
    private static let animationKey = "bot.statusMotion"
    private static let reactionKey = "bot.activityReaction"

    init(size: CGFloat, isInteractive: Bool = false) {
        self.size = size
        self.isInteractive = isInteractive
        let canvas = size * 1.4
        super.init(frame: NSRect(x: 0, y: 0, width: canvas, height: canvas))
        wantsLayer = true
        clipsToBounds = false
        face.frame = bounds
        face.autoresizingMask = [.width, .height]
        face.sizingOptions = []
        face.wantsLayer = true
        addSubview(face)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { isInteractive ? super.hitTest(point) : nil }

    func apply(
        _ motion: BotStatusMotion, cue: Int, turnSlot: Int? = nil, intensity: BotAppearance.Motion = .normal,
        accent: BotGesture? = nil
    ) {
        let beat = motion == .working ? turnSlot.map(BotTurn.beat(forSlot:)) : nil
        let newResult = motion == .finished && cue > self.cue
        self.cue = cue
        guard
            motion != self.motion || newResult || beat != turnBeat || intensity != self.intensity
                || accent != self.accent,
            let layer = face.layer
        else {
            return
        }
        self.intensity = intensity
        self.accent = accent
        turnBeat = beat
        turn = beat.map {
            BotTurn(start: Date.now.addingTimeInterval(Double($0) * BotWorkingPose.stridePeriod), repeats: true)
        }
        self.motion = motion
        layer.removeAnimation(forKey: Self.animationKey)
        layer.removeAnimation(forKey: Self.reactionKey)
        if let animation = Self.loop(
            motion, size: size, cue: cue, layer: layer, turnBeat: beat, intensity: intensity, accent: accent)
        {
            DockMotionPower.shared.install(animation, on: layer, key: Self.animationKey)
        }
    }

    func applyWorking(
        enabled: Bool, activity: BotChatActivity, id: String, intensity: BotAppearance.Motion = .normal
    ) {
        let change = self.activity.flatMap { activity.change(since: $0) }
        if self.activity == nil { alternate = BotAvatarPresentation.seed(for: id).isMultiple(of: 2) }
        self.activity = activity
        let wasMoving = motion == .working
        let accent = activity.workingBeat(id: id)
        let start = change == nil ? nil : face.layer?.presentation()?.transform
        apply(
            enabled ? BotStatusMotion(mood: activity.mood) : .resting, cue: 0, intensity: intensity, accent: accent)
        guard enabled, wasMoving, let change, let layer = face.layer,
            let stride = Self.loop(.working, size: size, cue: 0, layer: layer, intensity: intensity, accent: accent)
        else { return }

        let gesture = change.gesture(alternate: alternate)
        alternate.toggle()
        let reaction = CAKeyframeAnimation(keyPath: "transform")
        let duration = BotWorkingPose.reactionDuration
        let steps = Int((duration * 30).rounded())
        reaction.values =
            [NSValue(caTransform3D: start ?? layer.transform)]
            + (1...steps).map { step in
                let time = duration * Double(step) / Double(steps)
                let pose = BotWorkingPose.reaction(at: time, variation: gesture.rawValue)
                let frame = Self.transform(pose.adjusted(intensity), size: size, layer: layer)
                guard let start, time < 0.16 else { return frame }
                return NSValue(caTransform3D: Self.blend(start, into: frame.caTransform3DValue, phase: time / 0.16))
            }
        reaction.duration = duration
        stride.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + duration
        DockMotionPower.shared.install(stride, on: layer, key: Self.animationKey)
        layer.add(reaction, forKey: Self.reactionKey)
    }

    /// The face only uses planar transforms. Ease out the interrupted pose over the crouch.
    static func blend(_ start: CATransform3D, into end: CATransform3D, phase: Double) -> CATransform3D {
        let weight = phase * phase * (3 - 2 * phase)
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * weight }
        return CATransform3DMakeAffineTransform(
            CGAffineTransform(
                a: mix(start.m11, end.m11), b: mix(start.m12, end.m12),
                c: mix(start.m21, end.m21), d: mix(start.m22, end.m22),
                tx: mix(start.m41, end.m41), ty: mix(start.m42, end.m42)))
    }

    static func loop(
        _ motion: BotStatusMotion, size: CGFloat, cue: Int, layer: CALayer, turnBeat: Int? = nil,
        intensity: BotAppearance.Motion = .normal, accent: BotGesture? = nil
    ) -> CAKeyframeAnimation? {
        let (period, movingDuration): (TimeInterval, TimeInterval)
        switch motion {
        case .working: (period, movingDuration) = (BotWorkingPose.stridePeriod, BotWorkingPose.strideDuration)
        case .blocked:
            (period, movingDuration) = (BotStatusMotion.blockedShakePeriod, BotStatusMotion.blockedShakeDuration)
        case .finished:
            (period, movingDuration) = (BotStatusMotion.finishedNudgePeriod, BotWorkingPose.reactionDuration)
        case .resting: return nil
        }
        let steps = Int((movingDuration * 30).rounded())
        let beats = motion != .working ? 1 : turnBeat != nil ? BotTurn.beats : accent == nil ? 1 : 2
        let animation = CAKeyframeAnimation(keyPath: "transform")
        animation.duration = Double(beats) * period
        var times: [NSNumber] = []
        var frames: [NSValue] = []
        let peekBeat = turnBeat == 1 ? 3 : 1
        for beat in 0..<beats where beat != turnBeat {
            // The shared face renderer owns the turn. Keep the host planted for that beat.
            for step in 0...steps {
                let time = movingDuration * Double(step) / Double(steps)
                let pose: BotWorkingPose
                switch beat {
                case peekBeat: pose = .reaction(at: time, variation: (accent ?? .peek).rawValue)
                case 2: pose = .reaction(at: time, variation: BotGesture.doubleNod.rawValue)
                case 4: pose = .reaction(at: time, variation: BotGesture.skip.rawValue)
                default: pose = motion.pose(at: time, variation: cue, live: true)
                }
                times.append(NSNumber(value: (Double(beat) * period + time) / animation.duration))
                frames.append(transform(step == steps ? .rest : pose.adjusted(intensity), size: size, layer: layer))
            }
        }
        animation.values = frames + [transform(.rest, size: size, layer: layer)]
        animation.keyTimes = times + [1]
        animation.repeatCount = .infinity
        // Keep the loop installed across layer commits. Status changes remove it explicitly.
        animation.isRemovedOnCompletion = false
        return animation
    }

    private static func transform(_ pose: BotWorkingPose, size: CGFloat, layer: CALayer) -> NSValue {
        let direction: CGFloat = layer.superlayer?.isGeometryFlipped == true ? -1 : 1
        let center = CGPoint(
            x: (0.5 - layer.anchorPoint.x) * layer.bounds.width,
            y: (0.5 - layer.anchorPoint.y) * layer.bounds.height)
        let transform = CGAffineTransform(
            translationX: center.x + size * pose.reach,
            y: center.y + direction * size * 0.2 * pose.lift
        )
        .rotated(by: -direction * pose.rotation * .pi / 180)
        .scaledBy(x: pose.scaleX, y: pose.scaleY)
        .translatedBy(x: -center.x, y: -center.y)
        return NSValue(caTransform3D: CATransform3DMakeAffineTransform(transform))
    }
}
