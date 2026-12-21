import SwiftUI

/// What a Herm face shows. Each case is something Hermes reports, except
/// `happy` (hovered) and `sleepy` (hidden Bot), which Herm knows locally.
enum BotMood: String, CaseIterable, Sendable {
    case idle, happy, sleepy
    case thinking, tool, replying, done, failed, stopped
    case approval, clarify, queued, handoff, subagent
    case listening, compressing, offline

    /// States with ongoing motion; the rest hold a still pose without a clock.
    var moves: Bool {
        switch self {
        case .thinking, .tool, .replying, .approval, .clarify, .handoff, .subagent, .listening, .compressing: true
        default: false
        }
    }

    init(activity: BotActivityState) {
        switch activity {
        case .queued: self = .queued
        case .working: self = .tool
        case .waiting: self = .clarify
        case .completed: self = .done
        case .failed: self = .failed
        case .canceled: self = .stopped
        }
    }
}

extension BotMood {
    /// A live session ask that changes the face. Approval outranks clarify,
    /// which outranks compressing; nil keeps the busy or idle face.
    init?(ask: DockActivityState?, compacting: Bool = false) {
        switch ask {
        case .approval: self = .approval
        case .clarification: self = .clarify
        default:
            guard compacting else { return nil }
            self = .compressing
        }
    }

    init?(status: HermesStatus, compacting: Bool) {
        let ask: DockActivityState? =
            switch status {
            case .needsApproval: .approval
            case .needsClarification: .clarification
            default: nil
            }
        self.init(ask: ask, compacting: compacting)
    }
}

/// splitmix64 over a Bot's seed: the same profile ID always draws the same traits.
struct BotSeededRandom {
    var state: UInt64

    init(id: String) { state = BotAvatarPresentation.seed(for: id) }

    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }
}

/// The seeded traits of a Herm face, drawn in a 100-unit box.
struct HermFaceGenes: Equatable {
    enum Design {
        case current, tinted, rounded, geometric, classic
        var usesExpandedBodies: Bool { self == .current || self == .tinted }
        var usesRoundedOutlines: Bool { usesExpandedBodies || self == .rounded }
    }
    enum Body: Hashable { case pebble, orb, drop, bean, tile, hex, shield, cloud, ghost, capsule, triangle }
    enum Eyes: String {
        case display, pupil, pill, dot, visor, slit

        // Preserve the original order and count for exported and recognized faces.
        static let seeded: [Eyes] = [.pill, .dot, .visor, .slit]
    }
    enum LegacyAccessory: CaseIterable { case none, cap, beanie, shades, headphones }

    private static let classicBodies: [Body] = [.pebble, .orb, .drop, .bean, .tile]
    private static let geometricBodies: [Body] = [.pebble, .orb, .drop, .bean, .tile, .hex, .shield, .cloud, .ghost]
    private static let roundedBodies: [Body] = [.pebble, .orb, .drop, .bean, .tile, .cloud]
    private static let addedBodies: [Body] = [.capsule, .triangle, .hex]
    static let silhouettes = roundedBodies + addedBodies
    static let palettes = [
        ("#8fe3c8", "#2a957a"), ("#ffd27f", "#dd8429"), ("#ad9fff", "#5640dc"), ("#ff9f94", "#d03f37"),
        ("#8fc8ff", "#2b69dc"), ("#ffb47f", "#dc5c2a"), ("#f8a9e5", "#b93fa2"), ("#c9ea74", "#679a1a"),
        ("#80e2f1", "#1a8eac"), ("#ffdb70", "#c4940f"),
    ]
    static let grays = [("#f2f2f2", "#8a8a8a"), ("#e0e0e0", "#666666"), ("#fafafa", "#9c9c9c"), ("#d6d6d6", "#555555")]
    private static let liveHueAccents: [DockAccentColor] = [
        .coral, .orange, .amber, .green, .teal, .violet, .blue, .indigo, .pink, .tangerine,
    ]

    let palette: Int
    let gray: Int
    let body: Body
    let eyes: Eyes
    /// Resting lean in degrees, ±7.
    let tilt: Double
    let sparkle: Bool
    let legacyAccessory: LegacyAccessory

    var liveHueAccent: DockAccentColor { Self.liveHueAccents[palette] }

    init(id: String, design: Design = .current) {
        var random = BotSeededRandom(id: id)
        let variant = Int((random.state >> 32) % UInt64(Self.silhouettes.count))
        func pick(_ n: Int) -> Int { min(n - 1, Int(random.next() * Double(n))) }
        palette = pick(Self.palettes.count)
        gray = pick(Self.grays.count)
        let bodies =
            switch design {
            case .current, .tinted, .rounded: Self.roundedBodies
            case .geometric: Self.geometricBodies
            case .classic: Self.classicBodies
            }
        let originalBody = bodies[pick(bodies.count)]
        body =
            design.usesExpandedBodies && Self.addedBodies.indices.contains(variant)
            ? Self.addedBodies[variant] : originalBody
        eyes = Eyes.seeded[pick(Eyes.seeded.count)]
        tilt = (random.next() * 2 - 1) * 7
        sparkle = random.next() < 0.35
        legacyAccessory = design == .geometric ? LegacyAccessory.allCases[pick(LegacyAccessory.allCases.count)] : .none
    }
}

/// How a skin colors the faces: hued bodies by default, grays on paper-like
/// skins, the accent on screen skins. Ink outlines follow sticker-style skins.
enum HermFaceTone: Equatable {
    case hue, gray, accent

    init(theme: DockThemeID?) {
        switch theme {
        case .eInk, .mono: self = .gray
        case .terminal, .hud: self = .accent
        default: self = .hue
        }
    }

    /// Skins whose surfaces are glossy keep the face's sheen, rim light,
    /// highlight and sparkle; every other skin draws it matte.
    static func glossy(_ theme: DockThemeID?) -> Bool {
        theme == .glass || theme == .clay
    }

    static func plush(_ theme: DockThemeID?) -> Bool { theme == .clay }

    static func outline(_ theme: DockThemeID?) -> CGFloat? {
        switch theme {
        case .cartoon: 3.4
        case .brutalist: 4
        case .eInk: 3
        default: nil
        }
    }
}

/// Secondary motion follows the existing face clock. A still pose has no accessory motion.
struct HermFaceAccessoryMotion: Equatable {
    var x = 0.0
    var y = 0.0
    var angle = 0.0
    var flex = 0.0

    static func at(_ t: Double, accessory: HermFaceAccessory) -> Self {
        guard t > 0 else { return Self() }
        let settle = min(t * 5, 1)
        switch accessory {
        case .none: return Self()
        case .beret: return Self(x: sin(t * 3.3) * 1.8, angle: sin(t * 3.3 - 0.6) * 6 * settle)
        case .beanie: return Self(y: -abs(sin(t * 4.5)) * 1.8, flex: sin(t * 7.5 - 0.4) * settle)
        case .roundGlasses:
            let adjust = pow(max(0, sin(t * 1.75)), 8)
            return Self(y: -2.7 * adjust, angle: 2 * adjust)
        case .sunglasses:
            let dip = pow(max(0, sin(t * 1.45)), 6)
            return Self(x: 1.2 * dip, y: 2.8 * dip, angle: -5.5 * dip, flex: dip)
        case .bowTie: return Self(angle: sin(t * 5.4) * 3, flex: sin(t * 10.8))
        case .headphones: return Self(y: sin(t * 4.8) * 0.7, flex: sin(t * 4.8))
        case .scarf: return Self(flex: sin(t * 5.2 - 0.8) * settle)
        }
    }
}

/// Tiny absolute-command SVG path reader (M L H V C Q Z) for the face's fixed shapes.
enum HermFacePath {
    static func parse(_ d: String) -> Path {
        var tokens: [String] = []
        var current = ""
        func flush() {
            if !current.isEmpty {
                tokens.append(current)
                current = ""
            }
        }
        for ch in d {
            if ch.isLetter {
                flush()
                tokens.append(String(ch))
            } else if ch == " " || ch == "," {
                flush()
            } else if ch == "-" {
                flush()
                current = "-"
            } else {
                current.append(ch)
            }
        }
        flush()
        var path = Path()
        var i = 0
        var command = "M"
        var last = CGPoint.zero
        func number() -> CGFloat {
            defer { i += 1 }
            return i < tokens.count ? CGFloat(Double(tokens[i]) ?? 0) : 0
        }
        func point() -> CGPoint {
            let x = number()
            return CGPoint(x: x, y: number())
        }
        while i < tokens.count {
            if Double(tokens[i]) == nil {
                command = tokens[i]
                i += 1
                if command == "Z" {
                    path.closeSubpath()
                    continue
                }
            }
            switch command {
            case "M":
                last = point()
                path.move(to: last)
                command = "L"
            case "L":
                last = point()
                path.addLine(to: last)
            case "H":
                last.x = number()
                path.addLine(to: last)
            case "V":
                last.y = number()
                path.addLine(to: last)
            case "C":
                let a = point()
                let b = point()
                last = point()
                path.addCurve(to: last, control1: a, control2: b)
            case "Q":
                let c = point()
                last = point()
                path.addQuadCurve(to: last, control: c)
            default: i += 1
            }
        }
        return path
    }

    // Broader shoulders keep the moving eye pair inside the triangular face.
    static let roundedPeak = parse(
        "M37 15 Q50 0 63 15 Q79 37 93 70 Q99 86 80 89 Q50 96 20 89 Q1 86 7 70 Q21 37 37 15Z")
    static let circle = Path(ellipseIn: CGRect(x: 7, y: 7, width: 86, height: 86))

    static let bodies: [HermFaceGenes.Body: Path] = [
        .pebble: parse(
            "M19 30 C28 18 40 11 57 12 C77 12 87 27 92 45 C97 65 86 85 65 90 C46 94 20 89 11 73 C2 57 8 41 19 30Z"),
        .orb: parse(
            "M44 7 C62 5 79 18 86 34 C94 51 88 77 74 87 C61 97 37 94 23 81 C8 69 7 52 13 37 C18 23 28 10 44 7Z"),
        .drop: parse(
            "M42 14 C48 5 58 4 64 15 C74 31 87 42 90 57 C94 78 78 92 51 93 C25 94 8 82 9 64 C10 46 28 32 42 14Z"),
        .bean: parse(
            "M12 40 C17 17 39 9 55 18 C67 25 74 13 85 27 C94 39 92 62 84 76 C73 95 45 96 25 85 C8 75 7 59 12 40Z"),
        .tile: parse(
            "M15 22 C26 10 42 10 63 11 C81 11 90 18 91 38 L92 65 C91 85 79 92 62 91 L33 90 C17 89 9 78 9 62 L10 40 Q10 29 15 22Z"
        ),
        .cloud: parse(
            "M14 40 C10 25 22 14 36 18 C48 6 69 10 75 24 C90 24 97 41 89 54 C96 72 83 85 70 83 C60 96 43 94 33 86 C16 89 6 75 12 61 C5 55 7 45 14 40Z"
        ),
        .capsule: parse(
            "M33 33 H67 C82 33 93 45 93 62 C93 79 82 91 67 91 H33 C18 91 7 79 7 62 C7 45 18 33 33 33Z"),
        .triangle: parse(
            "M42 12 Q50 1 58 12 L90 73 Q99 91 81 92 H19 Q1 91 10 73Z"),
        .hex: parse(
            "M43 9 Q50 5 57 9 L86 25 Q92 29 92 36 V64 Q92 72 86 76 L57 92 Q50 96 43 92 L14 76 Q8 72 8 64 V36 Q8 29 14 25Z"
        ),
    ]

    /// Earlier outlines are used only when identifying already-saved Herm avatar PNGs.
    static let legacyBodies: [HermFaceGenes.Body: Path] = [
        .pebble: parse("M48 7 C72 5 93 24 92 51 C91 76 74 94 49 93 C24 92 7 75 8 50 C9 25 25 9 48 7Z"),
        .orb: parse("M50 8 C76 8 92 26 92 52 C92 77 75 92 50 92 C25 92 8 77 8 52 C8 26 24 8 50 8Z"),
        .drop: parse("M54 6 C70 18 92 34 92 58 C92 79 74 93 50 93 C26 93 9 78 9 57 C9 33 34 20 54 6Z"),
        .bean: parse(
            "M30 12 C46 4 60 16 72 12 C88 8 95 30 92 52 C89 78 70 93 47 92 C22 91 6 75 8 51 C10 33 16 19 30 12Z"),
        .tile: parse("M30 9 H70 C84 9 91 16 91 30 V70 C91 84 84 91 70 91 H30 C16 91 9 84 9 70 V30 C9 16 16 9 30 9Z"),
        .hex: parse(
            "M46 7 Q50 5 54 7 L89 26 Q93 28 93 33 V67 Q93 72 89 74 L54 93 Q50 95 46 93 L11 74 Q7 72 7 67 V33 Q7 28 11 26Z"
        ),
        .shield: parse(
            "M15 14 Q50 5 85 14 Q93 16 92 27 L88 49 Q84 75 55 92 Q50 95 45 92 Q16 75 12 49 L8 27 Q7 16 15 14Z"),
        .cloud: parse(
            "M12 43 C3 31 13 17 28 20 C34 4 59 4 68 19 C84 14 96 29 89 44 C100 57 91 75 79 77 C72 91 52 93 42 85 C26 93 11 83 12 69 C3 65 4 50 12 43Z"
        ),
        .ghost: parse(
            "M8 82 V48 C8 22 26 8 50 8 C74 8 92 22 92 48 V82 Q92 94 82 88 L74 83 Q70 80 65 85 Q58 95 50 90 Q42 95 35 85 Q30 80 26 83 L18 88 Q8 94 8 82Z"
        ),
    ]
    static let cap = parse("M23 25 Q24 8 41 4 Q59 0 70 21 L81 23 Q88 26 81 29 L24 30 Q19 29 23 25Z")
    static let capSeam = parse("M28 25 Q56 23 73 25")
    static let beanie = parse("M24 27 Q25 7 45 6 Q64 5 76 26 Q77 31 72 31 H29 Q23 31 24 27Z")
    static let beanieBand = parse("M26 26 H74")
    static let headphones = parse("M14 47 C14 3 86 3 86 47")
    static let glasses = parse("M42 48 H58 M24 42 L46 43 L43 56 Q34 61 26 54Z M54 43 L76 42 L74 54 Q66 61 57 56Z")
    static let beret = parse(
        "M24 24 C21 15 33 9 46 7 C59 4 74 8 76 15 C79 22 68 25 57 26 L34 30 Q26 31 24 24Z")
    static let beretFold = parse("M29 25 Q49 25 69 20")
    static let roundGlasses = parse("M46 48 Q50 45 54 48 M22 47 L27 48 M73 48 L78 47")
    static let bowTie = parse(
        "M48 79 Q37 73 31 75 Q28 79 31 86 Q36 89 48 83 H52 Q64 89 69 86 Q72 79 69 75 Q63 73 52 79Z")
    static let bowFold = parse("M38 80 L44 81 M56 81 L62 80")
    static let knitHat = parse("M27 25 C26 10 35 5 50 5 C64 5 73 13 73 25 Q70 31 50 30 Q29 30 27 25Z")
    static let knitCuff = parse("M28 23 Q48 27 71 22 Q76 23 75 29 Q52 36 27 31 Q24 28 28 23Z")
    static let knitSeams = parse("M36 21 Q36 14 42 10 M50 22 V9 M63 21 Q63 15 58 11")
    static let sunglassLens = parse("M26 42 Q35 40 45 41 Q48 42 47 46 L45 52 Q42 59 33 57 Q27 56 25 48 Q23 43 26 42Z")
    static let sunglassBridge = parse("M19 43 L27 44 M46 46 Q50 42 54 46 M73 44 L81 43")
    static let scarfWrap = parse("M23 73 Q48 84 76 73 Q81 76 76 83 Q51 93 25 83 Q19 80 23 73Z")
    static let scarfTail = parse("M59 81 Q69 79 71 83 L78 93 L74 98 L72 95 L69 98 L62 89Z")
    static let scarfFold = parse("M28 78 Q50 86 73 78 M67 85 L73 93")
    static let scarfWrapFold = parse("M28 78 Q50 86 73 78")
    static let scarfTailFold = parse("M67 85 L73 93")
    static let lensGlint = parse("M29 46 L38 43 M56 46 L65 43")

    /// Two cached passes give the plush its nap without generating new noise each frame.
    static let fleece: (light: Path, dark: Path) = {
        var random = BotSeededRandom(id: "clay-fleece")
        var light = Path()
        var dark = Path()
        for _ in 0..<1800 {
            let x = random.next() * 100
            let y = random.next() * 100
            let length = 0.28 + random.next() * 0.85
            let lean = (random.next() - 0.25) * 0.8
            light.move(to: CGPoint(x: x, y: y))
            light.addQuadCurve(
                to: CGPoint(x: x + lean, y: y - length), control: CGPoint(x: x + 0.44, y: y - length * 0.5))
            dark.move(to: CGPoint(x: x + 0.35, y: y + 0.45))
            dark.addLine(to: CGPoint(x: x + lean + 0.35, y: y + 0.45 - length))
        }
        return (light, dark)
    }()
    static let sheen = parse("M0 38 C28 18 72 18 100 38 V0 H0Z")
    static let happy = parse("M-7 3 Q0 -7 7 3")
    static let closed = parse("M-6.5 0 Q0 4 6.5 0")
    static let flat = parse("M-6 0 H6")
    static let cross = parse("M-5 -5 L5 5 M5 -5 L-5 5")
    static let squint = [parse("M-5 -5 L4 0 L-5 5"), parse("M5 -5 L-4 0 L5 5")]
    static let smile = parse("M43 66 Q50 72 57 66")
    static let frown = parse("M43 70 Q50 64 57 70")
    static let flatMouth = parse("M44 68 H56")
    static let check = parse("M-5 0 L-1.5 4 L5.5 -4")
    static let clockHand = parse("M0 -3 V0 L2.5 1.5")
}

/// Face-space motion in the 100-unit canvas. The eyes lead each turn,
/// with a pause at the destination so glances read even at small sizes.
struct HermFaceGesture {
    var gaze: CGSize = .zero
    var tilt = 0.0
    var yaw = 0.0
    var pitch = 0.0
    var bob = 0.0
    var dx = 0.0
    var squeeze = 0.0
    var handoffProgress = 0.5
    var handoffLift: Double { 4 * handoffProgress * (1 - handoffProgress) }

    init(mood: BotMood, pose: BotFacePose) {
        let t = pose.t
        func glance(_ period: Double, delay: Double = 0, travel: Double = 0.24) -> Double {
            let phase = (t - delay + period).truncatingRemainder(dividingBy: period)
            let edge = min(phase, period * 0.43 - phase)
            let p = min(1, max(0, edge / travel))
            return p * p * (3 - 2 * p)
        }

        func follow(_ period: Double, delay: Double = 0) -> Double {
            glance(period, delay: delay + 0.14, travel: 0.36)
        }

        switch mood {
        case .thinking:
            gaze = CGSize(width: 5 - 10 * glance(3.6), height: -7)
            let turn = follow(3.6)
            yaw = -0.42 * turn + 0.27 * follow(3.6, delay: 1.8)
            pitch = -3 * turn
            tilt = -5 * turn
        case .tool:
            gaze = CGSize(width: 6 * (glance(2.4) - glance(2.4, delay: 1.2)), height: 1)
            let scan = follow(2.4) - follow(2.4, delay: 1.2)
            yaw = 0.38 * scan
            tilt = 3 * scan
        case .replying:
            // A strong syllable, a softer echo, then a pause.
            let emphasis = glance(2.6)
            let beat = min(1, t.truncatingRemainder(dividingBy: 2.6) / 1.1)
            let nod = pow(sin(beat * 2 * .pi), 2) * (1 - 0.6 * beat)
            gaze = CGSize(width: -3 * emphasis, height: 2 * nod)
            yaw = -0.24 * follow(2.6)
            pitch = 5 * nod
            bob = -2.5 * emphasis + pitch * 0.5
        case .listening:
            gaze = CGSize(width: 3 * glance(3.2), height: -1)
            yaw = 0.34 * follow(3.2)
            tilt = 6 * follow(3.2)
        case .handoff:
            // The eyes follow the outgoing dot. Hold between throws.
            if t != 0 { handoffProgress = min(1, t.truncatingRemainder(dividingBy: 2.4) / 1.4) }
            gaze = CGSize(width: 7, height: t == 0 ? 0 : -6 * handoffLift)
            let push = follow(2.4)
            yaw = 0.32 * push
            tilt = 4 * push
            dx = 3 + 4 * push
            bob = -3 * push
        case .subagent:
            gaze = CGSize(width: 6 - 12 * glance(3.4), height: 5)
            yaw = 0.34 * (follow(3.4, delay: 1.7) - follow(3.4))
        case .approval:
            // Check the badge in the upper right, then look back to the user.
            let check = glance(3.2)
            gaze = CGSize(width: 6 * check, height: 2 - 7 * check)
            let turn = follow(3.2)
            yaw = 0.25 * turn
            pitch = -2 * turn
            bob = -4 * turn
        case .clarify:
            gaze = CGSize(width: -5 * glance(3), height: 2)
            let turn = follow(3)
            yaw = -0.24 * turn
            tilt = 7 - 12 * turn
        case .compressing:
            // The eyes press inward with the chevrons, then the head rebounds.
            squeeze = glance(2, travel: 0.36)
            pitch = 3 * squeeze
            bob = -4 * glance(2, delay: 0.85, travel: 0.4)
        case .idle, .queued:
            gaze = CGSize(width: pose.look.width * 200, height: pose.look.height * 200)
        case .sleepy, .offline, .done, .happy, .failed, .stopped:
            break
        }
    }
}

/// Orthographic projection of a rounded body rotating about its vertical axis.
struct BotTurnProjection {
    let width: Double
    let offset: Double
    let compression: Double
    let visibility: Double
    let shade: Double

    init(angle: Double) {
        let side = sin(angle)
        let front = cos(angle)
        width = 1 - 0.15 * side * side
        offset = 33 * side
        compression = max(0.18, front)
        visibility = min(1, max(0, (front + 0.12) * 3))
        shade = 0.085 * (1 - front)
    }
}

/// In the flat preset the paired eyes bank together as the head turns.
/// Lower the pair on tapered shapes only as it travels toward the edge.
struct BotScoutFace {
    let shape: HermFaceGenes.Body
    let centerY: Double
    let eyeAngle: Double
    let travel: Double

    init(genes: HermFaceGenes, yaw: Double) {
        shape = genes.body == .capsule ? .orb : genes.body
        let tapered = shape == .triangle || shape == .drop
        centerY = 50 + (tapered ? 10 * min(1, abs(yaw) / 0.4) : 0)
        travel = tapered ? 0.58 : 0.88
        eyeAngle = min(32, max(-32, -54 * yaw))
    }

    var path: Path {
        switch shape {
        case .orb: HermFacePath.circle
        case .triangle: HermFacePath.roundedPeak
        default: HermFacePath.bodies[shape]!
        }
    }
}

/// The whites stay fixed in the face. Only the pupils follow the gaze.
struct BotMuseEyes {
    static let white = Path(ellipseIn: CGRect(x: -13, y: -13, width: 26, height: 26))
    static let pupil = Path(ellipseIn: CGRect(x: -7, y: -7, width: 14, height: 14))
    static let glint = Path(ellipseIn: CGRect(x: -4, y: -5, width: 4, height: 4))

    static func offset(for gaze: CGSize) -> CGSize {
        let scale = min(0.78, 5.5 / max(1, hypot(gaze.width, gaze.height)))
        return CGSize(width: gaze.width * scale, height: gaze.height * scale)
    }

    static func draw(in eye: GraphicsContext, gaze: CGSize, ink: Color) {
        eye.fill(
            white,
            with: .radialGradient(
                Gradient(colors: [.white, .white, .white.opacity(0.65)]),
                center: CGPoint(x: -3, y: -4), startRadius: 0, endRadius: 18))
        eye.stroke(white, with: .color(ink.opacity(0.2)), lineWidth: 0.8)
        let offset = offset(for: gaze)
        var iris = eye
        iris.translateBy(x: offset.width, y: offset.height)
        iris.fill(pupil, with: .color(ink))
        iris.fill(glint, with: .color(.white.opacity(0.88)))
    }
}

extension BotFaceMark {
    private static let ink = hex("#15121c")

    /// Shared by the face canvas and its office character.
    static func bodyColor(id: String, theme: DockThemeID) -> Color {
        let colors = DockThemePalette(theme: theme)
        let tone = HermFaceTone(theme: theme)
        let genes = HermFaceGenes(id: id)
        return tone == .hue
            ? colors.fill(genes.liveHueAccent)
            : bodyColors(genes, tone: tone, colors: colors).0
    }

    private static func hex(_ value: String) -> Color {
        let rgb = UInt32(value.dropFirst(), radix: 16) ?? 0
        return Color(
            .sRGB, red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255)
    }

    /// Draws a Herm face into a `size` square at the context origin. Rings and
    /// hints reach 20% past the square, so give the canvas that margin.
    /// `theme` nil is the neutral face saved to Hermes as a PNG. `theme` colors
    /// the face (the skin); `ink` names the chrome it sits on, which outlines and
    /// rims must contrast with (Onyx on the camera notch). Nil inks with `theme`.
    static func draw(
        in ctx: inout GraphicsContext, id: String, size: CGFloat, mood: BotMood,
        pose: BotFacePose, theme: DockThemeID?, ink inkTheme: DockThemeID? = nil, originalColors: Bool = false,
        legacyIdentityHue: Bool = false, showsToolRing: Bool = true,
        accessory: HermFaceAccessory = .none, design: HermFaceGenes.Design = .current, turnAngle: Double = 0,
        appearance: BotAppearance = .herm, pointer: BotPointer? = nil, genes: HermFaceGenes? = nil
    ) {
        let genes = genes ?? HermFaceGenes(id: id, design: design)
        let colors = DockThemePalette(theme: theme ?? .glass)
        let chrome = inkTheme.map { DockThemePalette(theme: $0) } ?? colors
        let tone = HermFaceTone(theme: theme)
        // Unskinned exports retain their original colors so previously saved faces remain recognizable.
        let (lite, deep): (Color, Color)
        if theme != nil, tone == .hue, !originalColors {
            let color = colors.fill(legacyIdentityHue ? DockAccentColor.identity(for: id) : genes.liveHueAccent)
            (lite, deep) = (color, color.opacity(0.78))
        } else {
            (lite, deep) = bodyColors(genes, tone: tone, colors: colors)
        }
        let t = pose.t
        let moves = pose.t != 0
        ctx.scaleBy(x: size / 100, y: size / 100)
        if mood == .offline {
            ctx.addFilter(.grayscale(1))
            ctx.opacity = 0.5
        }
        if mood == .queued { ctx.opacity = 0.8 }

        let gesture = appearance.gesture(mood: mood, pose: pose, pointer: pointer)
        let scout = appearance == .scout ? BotScoutFace(genes: genes, yaw: gesture.yaw) : nil
        let silhouette = scout?.shape ?? genes.body
        let gaze = gesture.gaze
        let bob = gesture.bob
        let accessorySway = moves ? sin(t * (mood.moves ? 5.2 : 2.6) - 0.65) * min(1, t * 5) : 0

        let pulse = t.truncatingRemainder(dividingBy: 1.6) / 1.6
        func ring(
            _ r: Double, _ opacity: Double, _ width: Double, _ color: Color, dash: [CGFloat] = [], rotation: Double = 0
        ) {
            let circle = Path(ellipseIn: CGRect(x: 50 - r, y: 50 - r, width: r * 2, height: r * 2))
                .applying(
                    CGAffineTransform(translationX: 50, y: 50).rotated(by: rotation * .pi / 180).translatedBy(
                        x: -50, y: -50))
            var layer = ctx
            layer.opacity *= opacity
            layer.stroke(circle, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, dash: dash))
        }
        func dot(_ x: Double, _ y: Double, _ r: Double, _ color: Color, opacity: Double = 1, stroke: Bool = false) {
            var layer = ctx
            layer.opacity *= opacity
            let shape = Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
            layer.fill(shape, with: .color(color))
            if stroke { layer.stroke(shape, with: .color(chrome.primaryText.opacity(0.2)), lineWidth: 1.5) }
        }
        // Behind the body: the far half of the thinking dots and subagent orbits.
        func orbiters(front: Bool) {
            if mood == .thinking {
                for i in 0..<3 {
                    let a = t * 2.4 + Double(i) * 2.1
                    guard (sin(a) >= 0) == front else { continue }
                    dot(
                        50 + cos(a) * 34, 2 + sin(a) * 6, 4 * (1 + sin(a) * 0.25), colors.accent,
                        opacity: 0.55 + sin(a) * 0.35)
                }
            }
            if mood == .subagent {
                for i in 0..<2 {
                    let a = t * 1.8 + Double(i) * .pi
                    guard (sin(a) >= 0) == front else { continue }
                    dot(50 + cos(a) * 52, 62 + sin(a) * 12, 9, lite, stroke: true)
                }
            }
        }
        orbiters(front: false)

        let lift = min(1, -bob / 30)
        var shadow = ctx
        shadow.opacity *= 0.18 * (1 - lift * 0.5)
        let rx = 30 * (1 - lift * 0.4)
        shadow.fill(Path(ellipseIn: CGRect(x: 50 - rx, y: 93.4, width: rx * 2, height: 7.2)), with: .color(.black))

        let heading = turnAngle + gesture.yaw * (appearance == .puff ? 0.6 : 1)
        let turn = BotTurnProjection(angle: heading)
        var body = ctx
        body.translateBy(x: 50 + gesture.dx, y: 92 + bob)
        body.rotate(by: .degrees((scout == nil ? genes.tilt : 0) + gesture.tilt))
        body.scaleBy(x: turn.width, y: 1)
        body.translateBy(x: -50, y: -92)
        let shapes = design.usesRoundedOutlines ? HermFacePath.bodies : HermFacePath.legacyBodies
        let muse = appearance == .puff
        let shape = muse && silhouette == .triangle ? HermFacePath.roundedPeak : (scout?.path ?? shapes[silhouette]!)
        let plush = muse || (design.usesExpandedBodies && HermFaceTone.plush(theme))
        let graphite = scout != nil && (tone == .gray || (tone == .hue && silhouette == .orb && genes.gray == 0))
        let surface = graphite ? DockAccentColor.brandGraphite : lite
        if tone == .gray {
            body.fill(shape, with: .color(surface))
        } else if plush || scout != nil {
            drawSoftBody(shape, in: body, color: surface, showsFibers: plush && size >= 32)
        } else {
            body.fill(
                shape,
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: lite, location: 0), .init(color: deep, location: 0.62),
                        .init(color: deep, location: 1),
                    ]),
                    center: CGPoint(x: 34, y: 26), startRadius: 0, endRadius: 80))
        }
        var inside = body
        inside.clip(to: shape)
        let glossy = !plush && tone != .gray && HermFaceTone.glossy(theme)
        if glossy { inside.fill(HermFacePath.sheen, with: .color(.white.opacity(0.14))) }
        if appearance == .herm, !plush, tone != .gray {
            inside.fill(Path(ellipseIn: CGRect(x: -8, y: 82, width: 116, height: 48)), with: .color(deep.opacity(0.6)))
        }
        if mood == .failed {
            inside.fill(
                Path(CGRect(x: 0, y: 0, width: 100, height: 100)), with: .color(colors.destructive.opacity(0.2)))
        }
        if let outline = HermFaceTone.outline(theme) {
            body.stroke(shape, with: .color(chrome.primaryText), lineWidth: outline)
        } else if graphite && !glossy {
            body.stroke(shape, with: .color(chrome.primaryText.opacity(0.3)), lineWidth: 1.5)
        } else if glossy {
            body.stroke(
                shape,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: .white.opacity(0.7), location: 0),
                        .init(color: .white.opacity(0), location: 0.45),
                        .init(color: surface.opacity(0), location: 0.85),
                        .init(color: surface.opacity(0.8), location: 1),
                    ]),
                    startPoint: CGPoint(x: 50, y: 0), endPoint: CGPoint(x: 50, y: 100)), lineWidth: 2.4)
        }
        if glossy {
            let highlight = Path(ellipseIn: CGRect(x: -11, y: -6, width: 22, height: 12))
                .applying(CGAffineTransform(translationX: 33, y: 24).rotated(by: -24 * .pi / 180))
            inside.fill(highlight, with: .color(.white.opacity(0.55)))
            if scout == nil && genes.sparkle {
                var spark = inside
                spark.opacity *= moves ? 0.5 + sin(t * 3) * 0.35 : 0.85
                spark.fill(BotOrbitStar().path(in: CGRect(x: 66.5, y: 20, width: 15, height: 15)), with: .color(.white))
            }
        }

        // Headwear wraps around the silhouette. Eyes and glasses travel around
        // the front and disappear behind the rim. Leave the status ring alone.
        var features = body
        features.translateBy(x: 0, y: gesture.pitch)
        if heading != 0 {
            features.clip(to: shape)
            features.opacity *= turn.visibility
            features.translateBy(x: 50 + turn.offset * (scout?.travel ?? 1), y: 0)
            features.scaleBy(x: turn.compression, y: 1)
            features.translateBy(x: -50, y: 0)
            body.fill(
                shape,
                with: .radialGradient(
                    Gradient(colors: [.black.opacity(turn.shade * 0.25), .black.opacity(turn.shade * 1.35)]),
                    center: CGPoint(x: 50 - turn.offset * 0.75, y: 36), startRadius: 4, endRadius: 63))
        }
        let museCenter: CGFloat = silhouette == .capsule ? 61 : silhouette == .triangle ? 58 : 49
        if scout == nil, design.usesRoundedOutlines {
            var accessoryBody = body
            if heading != 0 {
                switch accessory {
                case .roundGlasses, .sunglasses, .bowTie: accessoryBody = features
                default: accessoryBody.translateBy(x: turn.offset * 0.12, y: 0)
                }
            }
            if silhouette == .capsule, accessory == .beret || accessory == .beanie {
                accessoryBody.translateBy(x: 0, y: 13)
            }
            if muse && (accessory == .roundGlasses || accessory == .sunglasses) {
                accessoryBody.translateBy(x: 50, y: museCenter)
                accessoryBody.scaleBy(x: 1.12, y: 1.12)
                accessoryBody.translateBy(x: -50, y: -49)
            }
            if design.usesExpandedBodies {
                drawAccessory(
                    accessory, in: accessoryBody, time: t, legacyPalette: design == .tinted ? colors : nil,
                    colorized: tone != .gray)
            } else {
                drawRoundedAccessory(accessory, in: accessoryBody, sway: accessorySway)
            }
        } else if scout == nil {
            drawLegacyAccessory(genes.legacyAccessory, in: body)
        }

        // Draw the eyes over eyewear so activity and blink expressions remain legible.
        let expression: Path? =
            switch mood {
            case .happy where appearance == .herm: nil
            case .done, .happy: HermFacePath.happy
            case .stopped: HermFacePath.flat
            case .offline, .sleepy: HermFacePath.closed
            case .failed: HermFacePath.cross
            default: nil
            }
        let squints = mood == .compressing
        let lid = mood == .queued ? 0.5 : pose.blink
        let wide: CGFloat = [BotMood.listening, .approval, .clarify].contains(mood) ? 1.12 : 1
        var face = features
        if let scout {
            face.translateBy(x: 50 + gaze.width * scout.travel, y: scout.centerY + gaze.height * 0.8)
            face.rotate(by: .degrees(scout.eyeAngle))
        } else if muse {
            face.translateBy(x: 50, y: museCenter)
        } else {
            face.translateBy(x: 50 + gaze.width, y: 49 + gaze.height)
        }
        let inkStroke = StrokeStyle(lineWidth: 4.4, lineCap: .round, lineJoin: .round)
        let eyes = appearance.eyes(for: genes)
        let eyeInk = scout == nil ? ink : Color.white
        if eyes == .visor && expression == nil && !squints {
            var visor = face
            visor.scaleBy(x: 1, y: lid)
            visor.fill(
                Path(roundedRect: CGRect(x: -20, y: -7.5, width: 40, height: 15), cornerRadius: 7.5),
                with: .color(ink))
        }
        let spacing = (muse ? 15.5 : eyes == .visor ? 9.0 : eyes == .display ? 11 : 13) - 2 * gesture.squeeze
        for (index, side) in [-1.0, 1.0].enumerated() {
            var eye = face
            eye.translateBy(x: side * spacing, y: 0)
            if squints {
                eye.stroke(HermFacePath.squint[index], with: .color(eyeInk), style: inkStroke)
            } else if let expression {
                eye.stroke(
                    expression, with: .color(eyeInk),
                    style: mood == .failed ? StrokeStyle(lineWidth: 3.6, lineCap: .round) : inkStroke)
            } else {
                eye.scaleBy(x: wide, y: wide * lid)
                switch eyes {
                case .pupil:
                    if accessory == .roundGlasses || accessory == .sunglasses { eye.scaleBy(x: 0.8, y: 0.8) }
                    BotMuseEyes.draw(in: eye, gaze: gaze, ink: ink)
                case .display:
                    eye.fill(
                        Path(roundedRect: CGRect(x: -5.6, y: -12, width: 11.2, height: 24), cornerRadius: 5.6),
                        with: .color(eyeInk))
                case .pill:
                    eye.fill(
                        Path(roundedRect: CGRect(x: -3.8, y: -8.5, width: 7.6, height: 17), cornerRadius: 3.8),
                        with: .color(ink))
                    eye.fill(Path(ellipseIn: CGRect(x: -0.5, y: -6, width: 3, height: 3)), with: .color(.white))
                case .dot:
                    eye.fill(Path(ellipseIn: CGRect(x: -6.2, y: -6.2, width: 12.4, height: 12.4)), with: .color(ink))
                    eye.fill(Path(ellipseIn: CGRect(x: 0.1, y: -4.1, width: 3.8, height: 3.8)), with: .color(.white))
                case .visor:
                    eye.fill(Path(ellipseIn: CGRect(x: -3.3, y: -3.3, width: 6.6, height: 6.6)), with: .color(.white))
                case .slit:
                    eye.rotate(by: .degrees(side * -12))
                    eye.fill(
                        Path(roundedRect: CGRect(x: -6.5, y: -2.7, width: 13, height: 5.4), cornerRadius: 2.7),
                        with: .color(ink))
                }
            }
        }
        let mouthStroke = StrokeStyle(lineWidth: 3.6, lineCap: .round)
        if scout == nil {
            switch mood {
            case .replying:
                let ry = moves ? 1.5 + abs(sin(t * 11) * sin(t * 3.3)) * 4.5 : 3
                features.fill(Path(ellipseIn: CGRect(x: 45, y: 68 - ry, width: 10, height: ry * 2)), with: .color(ink))
            case .done, .happy:
                features.stroke(HermFacePath.smile, with: .color(ink), style: mouthStroke)
            case .listening, .clarify:
                features.fill(Path(ellipseIn: CGRect(x: 47, y: 64.6, width: 6, height: 6.8)), with: .color(ink))
            case .failed: features.stroke(HermFacePath.frown, with: .color(ink), style: mouthStroke)
            case .stopped: features.stroke(HermFacePath.flatMouth, with: .color(ink), style: mouthStroke)
            default: break
            }

        }

        // In front: rings, waves, hints and the status badge, all in theme tokens.
        orbiters(front: true)
        switch mood {
        case .tool where showsToolRing:
            let rotation = (t * 300).truncatingRemainder(dividingBy: 360)
            ring(55, 0.9, 3, colors.accent, dash: [26, 320], rotation: rotation)
            ring(55, 0.35, 3, colors.accent, dash: [6, 340], rotation: rotation + 44)
        case .listening:
            for side in [-1.0, 1.0] {
                for i in 0..<2 {
                    let p = moves ? (t * 1.4 + Double(i) * 0.5).truncatingRemainder(dividingBy: 1) : Double(i) * 0.5
                    let x = 50 + side * (54 + p * 12)
                    var wave = Path()
                    wave.move(to: CGPoint(x: x, y: 38))
                    wave.addQuadCurve(to: CGPoint(x: x, y: 62), control: CGPoint(x: x + side * 7, y: 50))
                    var layer = ctx
                    layer.opacity *= (1 - p) * 0.85
                    layer.stroke(wave, with: .color(colors.accent), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                }
            }
        case .compressing:
            for side in [-1.0, 1.0] {
                let x = 50 + side * (60 - 6 * gesture.squeeze)
                var chevron = Path()
                chevron.addLines([CGPoint(x: x, y: 40), CGPoint(x: x - side * 7, y: 50), CGPoint(x: x, y: 60)])
                ctx.stroke(
                    chevron, with: .color(colors.accent),
                    style: StrokeStyle(lineWidth: 3.4, lineCap: .round, lineJoin: .round))
            }
        case .approval, .clarify:
            if moves { ring(50 + pulse * 16, (1 - pulse) * 0.6, 3, colors.warning) }
        case .queued:
            ring(55, 0.5, 2.5, chrome.metadataText, dash: [4, 8])
        case .handoff:
            let p = gesture.handoffProgress
            var arc = Path()
            arc.move(to: CGPoint(x: 72, y: 30))
            arc.addQuadCurve(to: CGPoint(x: 112, y: 30), control: CGPoint(x: 92, y: -14))
            var layer = ctx
            layer.opacity *= 0.5
            layer.stroke(
                arc, with: .color(colors.accent), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [2, 5]))
            dot(72 + p * 40, 30 - gesture.handoffLift * 22, 4.5, colors.accent, opacity: min(1, 12 * min(p, 1 - p)))
        default: break
        }

        let badge: Color? =
            switch mood {
            case .approval, .clarify: colors.warning
            case .failed: colors.destructive
            case .done: colors.success
            case .stopped, .queued: colors.metadataText
            default: nil
            }
        guard let badge else { return }
        var mark = ctx
        mark.translateBy(x: 84, y: 16)
        let disc = Path(ellipseIn: CGRect(x: -11, y: -11, width: 22, height: 22))
        mark.fill(disc, with: .color(badge))
        mark.stroke(disc, with: .color(theme == nil ? .white : chrome.surface), lineWidth: 3)
        // Glyphs are unreadable below this; the colored badge still carries the state.
        guard size >= 24 else { return }
        let glyph = StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)
        switch mood {
        case .approval, .clarify, .failed:
            mark.draw(
                Text(mood == .clarify ? "?" : "!").font(.system(size: 15, weight: .heavy)).foregroundColor(.white),
                at: .zero)
        case .done: mark.stroke(HermFacePath.check, with: .color(.white), style: glyph)
        case .stopped:
            mark.fill(
                Path(roundedRect: CGRect(x: -4, y: -4, width: 8, height: 8), cornerRadius: 1.5), with: .color(.white))
        case .queued:
            mark.stroke(
                Path(ellipseIn: CGRect(x: -5.5, y: -5.5, width: 11, height: 11)), with: .color(.white), lineWidth: 2)
            mark.stroke(HermFacePath.clockHand, with: .color(.white), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        default: break
        }
    }

    private static func drawSoftBody(_ shape: Path, in body: GraphicsContext, color: Color, showsFibers: Bool) {
        let light = CGPoint(x: 31, y: 25)
        body.fill(shape, with: .color(color))
        body.fill(
            shape,
            with: .radialGradient(
                Gradient(colors: [.white.opacity(0.48), .clear, .black.opacity(0.38)]),
                center: light, startRadius: 0, endRadius: 82))
        guard showsFibers else { return }
        var nap = body
        nap.clip(to: shape)
        let fuzzy = StrokeStyle(lineWidth: 0.43, lineCap: .round)
        nap.stroke(HermFacePath.fleece.dark, with: .color(.black.opacity(0.31)), style: fuzzy)
        nap.stroke(HermFacePath.fleece.light, with: .color(.white.opacity(0.21)), style: fuzzy)
        body.stroke(
            shape,
            with: .linearGradient(
                Gradient(colors: [.white.opacity(0.32), .clear, .black.opacity(0.20)]),
                startPoint: .zero, endPoint: CGPoint(x: 90, y: 100)), lineWidth: 0.8)
    }

    private static func drawAccessory(
        _ accessory: HermFaceAccessory, in body: GraphicsContext, time: Double,
        legacyPalette: DockThemePalette?, colorized: Bool
    ) {
        guard accessory != .none else { return }
        let ink = legacyPalette == nil ? Color.black : Self.ink
        let motion = HermFaceAccessoryMotion.at(time, accessory: accessory)
        let anchor: CGFloat =
            switch accessory {
            case .beret, .beanie: 26
            case .scarf, .bowTie: 81
            default: 49
            }
        var layer = body
        layer.translateBy(x: 50 + motion.x, y: anchor + motion.y)
        layer.rotate(by: .degrees(motion.angle))
        layer.translateBy(x: -50, y: -anchor)
        let seam = StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
        let shine = GraphicsContext.Shading.color(.white.opacity(0.43))

        func quilt(_ path: Path, in layer: GraphicsContext, accent: DockAccentColor? = nil) {
            let bounds = path.boundingRect
            let fabric = accent.flatMap { colorized ? legacyPalette?.fill($0) : nil } ?? ink
            layer.fill(path, with: .color(ink))
            layer.fill(
                path,
                with: .linearGradient(
                    Gradient(colors: [.white.opacity(0.32), fabric.opacity(0.87), fabric.opacity(0.50)]),
                    startPoint: CGPoint(x: bounds.minX, y: bounds.minY),
                    endPoint: CGPoint(x: bounds.midX, y: bounds.maxY)))
            layer.stroke(path, with: .color(ink.opacity(0.82)), lineWidth: 1.25)
        }

        switch accessory {
        case .none: break
        case .beret:
            quilt(HermFacePath.beret, in: layer, accent: .indigo)
            quilt(Path(ellipseIn: CGRect(x: 46, y: 3, width: 7, height: 6)), in: layer, accent: .indigo)
            layer.stroke(HermFacePath.beretFold, with: shine, style: seam)
        case .beanie:
            quilt(HermFacePath.knitHat, in: layer, accent: .coral)
            layer.stroke(HermFacePath.knitSeams, with: shine, style: seam)
            quilt(HermFacePath.knitCuff, in: layer, accent: .coral)
            let pom = Path(ellipseIn: CGRect(x: 44, y: 0 - motion.flex * 1.8, width: 12, height: 10))
            quilt(pom, in: layer, accent: .coral)
        case .roundGlasses:
            layer.stroke(HermFacePath.roundGlasses, with: .color(ink), style: seam)
            for x in [25.0, 53.0] {
                let lens = Path(ellipseIn: CGRect(x: x, y: 37, width: 22, height: 24))
                layer.fill(lens, with: .color(.white.opacity(0.12)))
                layer.stroke(lens, with: .color(ink), lineWidth: 3.2)
                layer.stroke(lens, with: shine, lineWidth: 0.7)
            }
        case .sunglasses:
            let lens = HermFacePath.sunglassLens
            let mirrored = lens.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 100, ty: 0))
            layer.stroke(HermFacePath.sunglassBridge, with: .color(ink), style: seam)
            let lensColors: [Color] =
                legacyPalette == nil
                ? [.white.opacity(0.20), .black.opacity(0.80)]
                : [ink.opacity(0.85), ink.opacity(0.30)]
            for shape in [lens, mirrored] {
                if legacyPalette == nil { layer.fill(shape, with: .color(ink)) }
                layer.fill(
                    shape,
                    with: .linearGradient(
                        Gradient(colors: lensColors),
                        startPoint: CGPoint(x: 50, y: 42), endPoint: CGPoint(x: 50, y: 57)))
                layer.stroke(shape, with: .color(ink), lineWidth: 2.8)
            }
            var reflection = layer
            reflection.translateBy(x: motion.flex * 3, y: 0)
            reflection.stroke(HermFacePath.lensGlint, with: shine, style: seam)
        case .bowTie:
            var ribbons = layer
            ribbons.translateBy(x: 50, y: 81)
            ribbons.scaleBy(x: 1 + 0.06 * motion.flex, y: 1 - 0.12 * motion.flex)
            ribbons.translateBy(x: -50, y: -81)
            quilt(HermFacePath.bowTie, in: ribbons, accent: .coral)
            ribbons.stroke(HermFacePath.bowFold, with: shine, style: seam)
            quilt(Path(roundedRect: CGRect(x: 45, y: 77, width: 10, height: 9), cornerRadius: 3), in: layer)
        case .headphones:
            layer.stroke(
                HermFacePath.headphones, with: .color(ink), style: StrokeStyle(lineWidth: 7, lineCap: .round))
            layer.stroke(HermFacePath.headphones, with: shine, style: seam)
            for side in [-1.0, 1.0] {
                let width = 13 + side * motion.flex * 1.7
                let cup = Path(
                    roundedRect: CGRect(x: 50 + 35 * side - width / 2, y: 43, width: width, height: 21),
                    cornerRadius: 5)
                quilt(cup, in: layer)
            }
        case .scarf:
            var tail = layer
            tail.translateBy(x: 65, y: 81)
            tail.rotate(by: .degrees(motion.flex * 13))
            tail.translateBy(x: -65, y: -81)
            quilt(HermFacePath.scarfTail, in: tail, accent: .teal)
            tail.stroke(HermFacePath.scarfTailFold, with: shine, style: seam)
            quilt(HermFacePath.scarfWrap, in: layer, accent: .teal)
            layer.stroke(HermFacePath.scarfWrapFold, with: shine, style: seam)
        }
    }

    private static func drawRoundedAccessory(_ accessory: HermFaceAccessory, in body: GraphicsContext, sway: Double) {
        guard accessory != .none else { return }
        let anchorY: CGFloat =
            switch accessory {
            case .beret, .beanie: 26
            case .roundGlasses, .headphones, .sunglasses: 49
            case .bowTie, .scarf: 81
            case .none: 0
            }
        var layer = body
        layer.translateBy(x: 50, y: anchorY + sway * 0.8)
        layer.rotate(by: .degrees(sway * (accessory == .roundGlasses || accessory == .sunglasses ? 1.6 : 4)))
        layer.translateBy(x: -50, y: -anchorY)
        let fine = StrokeStyle(lineWidth: 2.7, lineCap: .round, lineJoin: .round)
        let fold = Color.white.opacity(0.24)
        switch accessory {
        case .none: break
        case .beret:
            layer.fill(HermFacePath.beret, with: .color(ink))
            layer.fill(Path(ellipseIn: CGRect(x: 46, y: 3, width: 7, height: 6)), with: .color(ink))
            layer.stroke(HermFacePath.beretFold, with: .color(fold), style: fine)
        case .roundGlasses:
            layer.stroke(HermFacePath.roundGlasses, with: .color(ink), style: fine)
            for x in [26.0, 53.0] {
                let lens = Path(ellipseIn: CGRect(x: x, y: 37, width: 21, height: 24))
                layer.stroke(lens, with: .color(ink), style: fine)
            }
        case .bowTie:
            layer.fill(HermFacePath.bowTie, with: .color(ink))
            layer.fill(
                Path(roundedRect: CGRect(x: 46, y: 77, width: 8, height: 8), cornerRadius: 3),
                with: .color(ink))
            layer.stroke(HermFacePath.bowFold, with: .color(fold), style: fine)
        case .headphones:
            layer.stroke(
                HermFacePath.headphones, with: .color(ink),
                style: StrokeStyle(lineWidth: 3.6, lineCap: .round))
            for x in [9.0, 81.0] {
                layer.fill(
                    Path(roundedRect: CGRect(x: x, y: 43, width: 10, height: 18), cornerRadius: 4),
                    with: .color(ink))
            }
        case .beanie:
            layer.fill(HermFacePath.knitHat, with: .color(ink))
            layer.fill(Path(ellipseIn: CGRect(x: 45, y: 0, width: 10, height: 9)), with: .color(ink))
            layer.stroke(HermFacePath.knitSeams, with: .color(fold), style: fine)
            layer.fill(HermFacePath.knitCuff, with: .color(ink))
            layer.fill(HermFacePath.knitCuff, with: .color(fold))
        case .sunglasses:
            layer.stroke(HermFacePath.sunglassBridge, with: .color(ink), style: fine)
            let lens = HermFacePath.sunglassLens
            let right = lens.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 100, ty: 0))
            for shape in [lens, right] {
                layer.fill(shape, with: .color(ink.opacity(0.55)))
                layer.stroke(shape, with: .color(ink), style: fine)
            }
        case .scarf:
            layer.fill(HermFacePath.scarfTail, with: .color(ink))
            layer.fill(HermFacePath.scarfWrap, with: .color(ink))
            layer.stroke(HermFacePath.scarfFold, with: .color(fold), style: fine)
        }
    }

    private static func drawLegacyAccessory(_ accessory: HermFaceGenes.LegacyAccessory, in body: GraphicsContext) {
        let detail = Color.white.opacity(0.55)
        let trim = StrokeStyle(lineWidth: 2.8, lineCap: .round, lineJoin: .round)
        switch accessory {
        case .none:
            break
        case .cap:
            body.fill(HermFacePath.cap, with: .color(ink))
            body.stroke(HermFacePath.capSeam, with: .color(detail), style: trim)
        case .beanie:
            body.fill(Path(ellipseIn: CGRect(x: 42, y: 1, width: 12, height: 12)), with: .color(ink))
            body.fill(HermFacePath.beanie, with: .color(ink))
            body.stroke(HermFacePath.beanieBand, with: .color(detail), style: trim)
        case .shades:
            body.fill(HermFacePath.glasses, with: .color(ink.opacity(0.22)))
            body.stroke(HermFacePath.glasses, with: .color(ink), style: trim)
        case .headphones:
            body.stroke(
                HermFacePath.headphones, with: .color(ink),
                style: StrokeStyle(lineWidth: 5, lineCap: .round))
            for x in [9.0, 80.0] {
                body.fill(
                    Path(roundedRect: CGRect(x: x, y: 41, width: 11, height: 24), cornerRadius: 5),
                    with: .color(ink))
                body.fill(
                    Path(roundedRect: CGRect(x: x + 3.5, y: 46, width: 4, height: 14), cornerRadius: 2),
                    with: .color(detail))
            }
        }
    }

    private static func bodyColors(_ genes: HermFaceGenes, tone: HermFaceTone, colors: DockThemePalette) -> (
        Color, Color
    ) {
        switch tone {
        case .hue: return (hex(HermFaceGenes.palettes[genes.palette].0), hex(HermFaceGenes.palettes[genes.palette].1))
        case .gray: return (hex(HermFaceGenes.grays[genes.gray].0), hex(HermFaceGenes.grays[genes.gray].1))
        case .accent:
            func mix(_ a: Color, _ b: NSColor, _ amount: CGFloat) -> Color {
                let base = NSColor(a).usingColorSpace(.sRGB) ?? .gray
                return Color(nsColor: base.blended(withFraction: amount, of: b) ?? base)
            }
            return (
                mix(colors.accent, .white, 0.3),
                mix(colors.accent, NSColor(colors.background).usingColorSpace(.sRGB) ?? .black, 0.5)
            )
        }
    }
}
