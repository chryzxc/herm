import AppKit
import SwiftUI

extension EnvironmentValues {
    /// On where many Bots work at once. Their faces play a recorded expression in the render
    /// server instead of redrawing on the main thread 15 times a second each. A recorded face
    /// does not follow the pointer.
    @Entry var botExpressionLoops = false
}

/// A working face's expression drawn once, as a row of frames. Every card showing the same
/// face shares the strip.
struct BotExpressionStrip: Hashable {
    static let frames = 36
    static let frameRate = 15.0
    /// Starts between glances and holds one blink. It plays forward then back, so accessories
    /// and faces whose own rhythms never line up still loop without a jump.
    static let start = 1.2

    let seed: String
    let appearance: BotAppearance
    let accessory: HermFaceAccessory
    let mood: BotMood
    let theme: DockThemeID
    let ink: DockThemeID
    let scheme: ColorScheme
    let size: CGFloat
    let scale: CGFloat

    @MainActor private static var strips = BotAvatarCache<Self, CGImage>(
        countLimit: 32, byteLimit: 24 * 1_024 * 1_024)

    /// One frame's side, on whole pixels so neighbors never bleed into each other.
    var side: CGFloat { (size * 1.4 * scale).rounded(.up) / scale }

    static func pose(_ frame: Int) -> BotFacePose {
        .at(start + Double(frame) / frameRate, busy: true)
    }

    @MainActor var image: CGImage? {
        if let cached = Self.strips[self] { return cached }
        let genes = HermFaceGenes(id: seed)
        let side = side
        let renderer = ImageRenderer(
            content: Canvas { context, _ in
                for frame in 0..<Self.frames {
                    var cell = context
                    cell.translateBy(x: CGFloat(frame) * side, y: 0)
                    cell.clip(to: Path(CGRect(x: 0, y: 0, width: side, height: side)))
                    cell.translateBy(x: (side - size) / 2, y: (side - size) / 2)
                    BotFaceMark.draw(
                        in: &cell, id: seed, size: size, mood: mood, pose: Self.pose(frame), theme: theme, ink: ink,
                        showsToolRing: false, accessory: accessory, appearance: appearance, genes: genes)
                }
            }
            .frame(width: side * CGFloat(Self.frames), height: side)
            .environment(\.colorScheme, scheme))
        renderer.scale = scale
        guard let image = renderer.cgImage else { return nil }
        Self.strips.insert(image, for: self, cost: image.bytesPerRow * image.height)
        return image
    }
}

/// Plays a recorded face, or breathes an uploaded picture, without a main-thread frame.
struct BotExpressionLoop: NSViewRepresentable {
    /// A `CGImage` strip, or an `NSImage` picture when `frames` is 1.
    let contents: AnyObject
    let frames: Int
    /// Offsets the loop so a group never blinks in unison.
    let id: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dockHostVisible) private var hostVisible

    func makeNSView(context: Context) -> BotExpressionLoopView { BotExpressionLoopView() }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: BotExpressionLoopView, context: Context) -> CGSize? {
        DockLayerMotion.proposedSize(proposal)
    }

    func updateNSView(_ view: BotExpressionLoopView, context: Context) {
        view.configure(
            contents, frames: frames, phase: Double(BotAvatarPresentation.seed(for: id) % 1000) / 1000,
            playing: hostVisible && !reduceMotion)
    }

    static func dismantleNSView(_ view: BotExpressionLoopView, coordinator: ()) {
        view.sprite.removeAllAnimations()
    }
}

final class BotExpressionLoopView: NSView {
    static let loopKey = "bot.expression"
    /// The uploaded picture's zoom, matching `BotFacePose`'s busy bob.
    private static let breath = (rest: 1.03, reach: 0.03, half: Double.pi / 7)

    let sprite = CALayer()
    private var frames = 1
    private var phase = 0.0
    private var playing = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = true
        layer?.addSublayer(sprite)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        withoutActions {
            sprite.bounds = CGRect(origin: .zero, size: bounds.size)
            sprite.position = CGPoint(x: bounds.midX, y: bounds.midY)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { play() }
    }

    func configure(_ contents: AnyObject, frames: Int, phase: Double, playing: Bool) {
        let replaced = (sprite.contents as AnyObject?) !== contents || self.frames != frames
        guard replaced || self.phase != phase || self.playing != playing else { return }
        self.frames = frames
        self.phase = phase
        self.playing = playing
        if replaced {
            withoutActions {
                sprite.contents = contents
                sprite.contentsGravity = frames > 1 ? .resize : .resizeAspectFill
                sprite.contentsRect = Self.crop(0, of: frames)
                let zoom = frames > 1 ? 1 : Self.breath.rest
                sprite.transform = CATransform3DMakeScale(zoom, zoom, 1)
            }
        }
        play()
    }

    // A recreated view (including a reveal) rejoins its identity's current frame.
    private static let epoch = CACurrentMediaTime()

    private func play() {
        sprite.removeAnimation(forKey: Self.loopKey)
        guard playing else { return }
        DockMotionPower.shared.install(Self.loop(frames: frames, phase: phase), on: sprite, key: Self.loopKey)
    }

    static func loop(frames: Int, phase: Double) -> CAAnimation {
        let loop: CAPropertyAnimation
        if frames > 1 {
            let steps = CAKeyframeAnimation(keyPath: "contentsRect")
            steps.values = (0..<frames).map { NSValue(rect: crop($0, of: frames)) }
            steps.calculationMode = .discrete
            steps.duration = Double(frames) / BotExpressionStrip.frameRate
            loop = steps
        } else {
            let zoom = CABasicAnimation(keyPath: "transform.scale")
            zoom.fromValue = breath.rest - breath.reach
            zoom.toValue = breath.rest + breath.reach
            zoom.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            zoom.duration = breath.half
            loop = zoom
        }
        loop.beginTime = epoch
        loop.autoreverses = true
        loop.repeatCount = .infinity
        loop.timeOffset = phase * loop.duration * 2
        return loop
    }

    private static func crop(_ frame: Int, of frames: Int) -> CGRect {
        CGRect(x: CGFloat(frame) / CGFloat(frames), y: 0, width: 1 / CGFloat(frames), height: 1)
    }

    private func withoutActions(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
