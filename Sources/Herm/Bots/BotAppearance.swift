import SwiftUI

/// Local rendering preferences. Saved images always use the original seeded traits.
enum BotAppearance: String, Codable, CaseIterable, Sendable {
    case scout, herm, puff

    var title: String {
        switch self {
        case .scout: "Blink"
        case .herm: "Wave"
        case .puff: "Plush"
        }
    }

    func tracksPointer(in mood: BotMood) -> Bool { self != .herm || mood == .happy }
    var idle: Bool { self != .herm }
    var spins: Bool { self == .herm }

    // The first appearance picker saved a collection of independent settings.
    // Preserve display faces on upgrade without carrying stale overrides into a preset.
    private enum LegacyKey: CodingKey { case style, eyes }
    init(from decoder: Decoder) throws {
        if let saved = try? decoder.singleValueContainer().decode(String.self) {
            self = Self(rawValue: saved) ?? .scout
        } else {
            let old = try decoder.container(keyedBy: LegacyKey.self)
            let style = try old.decodeIfPresent(String.self, forKey: .style)
            let eyes = try old.decodeIfPresent(String.self, forKey: .eyes)
            self = style == "digital" || eyes == "display" ? .scout : .herm
        }
    }

    func accessory(for bot: BotSummary) -> HermFaceAccessory {
        if self == .scout { return .none }
        return bot.liveFaceAccessory
    }

    func eyes(for genes: HermFaceGenes) -> HermFaceGenes.Eyes {
        switch self {
        case .scout: .display
        case .puff: .pupil
        case .herm: genes.eyes
        }
    }

    enum Motion {
        case gentle, subtle, normal
        var amplitude: Double { self == .gentle ? 0.38 : self == .subtle ? 0.55 : 1 }
    }
    var motion: Motion { self == .puff ? .gentle : .subtle }

    // Eyes acquire each target before the head follows. The short second look
    // shifts just the eyes, leaving the silhouette still between turns.
    private static func scoutIdle(at time: Double, gesture: inout HermFaceGesture) {
        let t = time.truncatingRemainder(dividingBy: 9.6)
        func ease(_ start: Double, _ duration: Double) -> Double {
            let x = min(1, max(0, (t - start) / duration))
            return x * x * (3 - 2 * x)
        }
        func look(_ start: Double, _ end: Double) -> Double {
            ease(start, 0.16) - ease(end, 0.22)
        }
        func turn(_ start: Double, _ end: Double) -> Double {
            ease(start + 0.12, 0.42) - ease(end + 0.08, 0.44)
        }
        let right = look(0, 1.65)
        let check = look(0.85, 1.34)
        let left = look(3.1, 4.34)
        let up = look(6.35, 7.15)
        let yaw = turn(0, 1.65) - 0.88 * turn(3.1, 4.34)
        gesture.gaze = CGSize(
            width: 7 * (right - left) - 4 * check + 2 * up,
            height: -2 * right + 5 * check + 4 * left - 6 * up)
        gesture.yaw = 0.4 * yaw
        gesture.tilt = 4 * yaw - 2 * turn(6.35, 7.15)
        gesture.pitch = 1.5 * turn(3.1, 4.34) - 2 * turn(6.35, 7.15)
    }

    func gesture(mood: BotMood, pose: BotFacePose, pointer: BotPointer? = nil) -> HermFaceGesture {
        var timed = pose
        if self == .puff { timed.t *= 0.72 }
        // Static activity poses can carry a fixed gaze even with the clock paused.
        let resting = self == .scout && timed.t == 0
        var gesture = resting ? HermFaceGesture(mood: .idle, pose: .rest) : HermFaceGesture(mood: mood, pose: timed)
        if mood == .idle, timed.t != 0, self == .scout {
            Self.scoutIdle(at: timed.t, gesture: &gesture)
        } else if mood == .idle, timed.t != 0, self == .puff {
            let phase = timed.t.truncatingRemainder(dividingBy: 6)
            let side = phase < 3 ? -1.0 : 1.0
            let age = phase.truncatingRemainder(dividingBy: 3)
            func glance(_ delay: Double) -> Double {
                let travel = 0.85
                let progress = min(1, max(0, min(age - delay, 1.9 + delay - age) / travel))
                return progress * progress * (3 - 2 * progress)
            }
            let look = glance(0)
            let turn = glance(0.15)
            gesture.gaze = CGSize(width: 6 * side * look, height: -2 * look)
            gesture.yaw = 0.4 * side * turn
            gesture.tilt = 3 * side * turn
        }
        if self == .puff {
            gesture.yaw *= 0.48
            gesture.tilt *= 1.5
            if mood == .idle || mood == .listening || mood == .replying || mood == .tool {
                let phase = timed.t.truncatingRemainder(dividingBy: 3)
                let nod = pow(sin(.pi * min(1, max(0, phase - 0.8) / 0.85)), 2)
                gesture.pitch += 4 * nod
                let float = sin(phase * .pi / 3)
                gesture.bob -= 5 * float * float
                gesture.tilt += 3 * sin(phase * 2 * .pi / 3)
            }
        }
        if let pointer, tracksPointer(in: mood) {
            // The eyes acquire the target first, the head eases in behind them.
            let weight = pointer.weight
            let focus = min(1, weight * 2)
            gesture.gaze.width += (pointer.target.width * 7 - gesture.gaze.width) * focus
            gesture.gaze.height += (pointer.target.height * 6 - gesture.gaze.height) * focus
            gesture.yaw += (pointer.head.width * 0.42 - gesture.yaw) * weight
            gesture.pitch += (pointer.head.height * 4 - gesture.pitch) * weight
            gesture.tilt += (pointer.head.width * 5 - gesture.tilt) * weight
        }
        if self == .herm {
            gesture.yaw *= 0.55
            gesture.pitch *= 0.55
            gesture.tilt *= 0.55
        }
        gesture.dx *= motion.amplitude
        gesture.bob *= self == .puff ? 1 : motion.amplitude
        return gesture
    }
}

@MainActor
final class BotAppearanceStore: ObservableObject {
    static let shared = BotAppearanceStore()
    private let defaults: UserDefaults
    private static let key = "herm.botAppearance"
    private struct Preferences: Codable {
        var version: Int? = 2
        var standard = BotAppearance.scout
        var overrides: [String: BotAppearance] = [:]
    }
    @Published private var preferences: Preferences {
        didSet { persist() }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        guard let data = defaults.data(forKey: Self.key),
            let saved = try? JSONDecoder().decode(Preferences.self, from: data)
        else {
            preferences = Preferences()
            return
        }
        if saved.version == nil {
            // Older saves wrote Classic even when only a profile override changed.
            // Mark the upgrade so choosing Wave later survives the next launch.
            preferences = Preferences(
                standard: saved.standard == .herm ? .scout : saved.standard, overrides: saved.overrides)
            persist()
        } else {
            preferences = saved
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(preferences) { defaults.set(data, forKey: Self.key) }
    }

    var standard: BotAppearance {
        get { preferences.standard }
        set { preferences.standard = newValue }
    }

    func appearance(for profileID: String?) -> BotAppearance {
        profileID.flatMap { self[$0] } ?? standard
    }

    subscript(profileID: String) -> BotAppearance? {
        get { preferences.overrides[profileID] }
        set { preferences.overrides[profileID] = newValue }
    }
}

struct BotPointer {
    var target: CGSize
    var head: CGSize
    var weight: CGFloat
}

private struct BotPointerResponse<Content: View>: View, Animatable {
    nonisolated var pointer: BotPointer
    var content: (BotPointer?) -> Content

    nonisolated var animatableData: AnimatablePair<CGSize.AnimatableData, CGFloat> {
        get { .init(pointer.head.animatableData, pointer.weight) }
        set {
            pointer.head.animatableData = newValue.first
            pointer.weight = newValue.second
        }
    }

    var body: some View { content(pointer.weight > 0 ? pointer : nil) }
}

/// Track only inside the existing avatar hit area. No global mouse monitor or idle timer.
struct BotPointerTracking<Content: View>: View {
    let enabled: Bool
    let size: CGFloat
    @ViewBuilder var content: (BotPointer?) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dockHostVisible) private var visible
    @State private var target = CGSize.zero
    @State private var active = false

    var body: some View {
        if enabled && !reduceMotion && visible {
            BotPointerResponse(
                pointer: BotPointer(target: target, head: target, weight: active ? 1 : 0), content: content
            )
            .animation(.dockEase(duration: 0.18), value: target)
            .animation(.dockEase(duration: 0.22), value: active)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    target = Self.direction(point, size: size)
                    active = true
                case .ended: active = false
                }
            }
            .onDisappear { active = false }
        } else {
            content(nil)
        }
    }

    static func direction(_ point: CGPoint, size: CGFloat) -> CGSize {
        func axis(_ value: CGFloat) -> CGFloat { min(1, max(-1, value * 2 / max(1, size) - 1)) }
        return CGSize(width: axis(point.x), height: axis(point.y))
    }
}
