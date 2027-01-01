import SwiftUI

struct BotAvatarSource: Equatable {
    let bot: BotSummary
    let imageData: Data?
}

/// Deterministic visual identity for built-in Bot roles. Stored Hermes assets
/// still take precedence; this only improves the local fallback avatar.
enum BotAvatarPresentation {
    // Profile IDs are Hermes-owned and can be added or renamed. FNV-1a is
    // stable across launches, unlike Swift's randomized Hasher, so every
    // dynamic bot keeps the same fallback identity without a role table.
    static func seed(for profileID: String) -> UInt64 {
        profileID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().utf8.reduce(
            UInt64(14_695_981_039_346_656_037)
        ) {
            ($0 ^ UInt64($1)) &* 1_099_511_628_211
        }
    }

    static func face(for status: BotMood, hovered: Bool, animated: Bool, hidden: Bool) -> BotMood {
        hovered && animated && !hidden && status == .idle ? .happy : status
    }

    static func hue(for profileID: String) -> Double {
        profileID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? 0.68 : Double(seed(for: profileID) % 360) / 360
    }

    static func palette(for profileID: String) -> [Color] {
        let color = DockAccentColor.identity(for: profileID).fill
        return [color, color.opacity(0.75)]
    }
}

/// One upright turn for hover greetings and working Bots in either notch.
struct BotTurn: Hashable {
    static let duration = 2.2
    static let beats = 6
    static func beat(forSlot slot: Int) -> Int { 1 + 2 * (slot % (beats / 2)) }
    static let interval = Double(beats) * BotWorkingPose.stridePeriod
    let start: Date
    let repeats: Bool

    func elapsed(at date: Date) -> Double {
        let elapsed = date.timeIntervalSince(start)
        return repeats && elapsed >= 0 ? elapsed.truncatingRemainder(dividingBy: Self.interval) : elapsed
    }

    func angle(at date: Date) -> Double {
        let time = elapsed(at: date)
        guard time > 0, time < Self.duration else { return 0 }
        let phase = time / Self.duration
        return phase * phase * (3 - 2 * phase) * 2 * .pi
    }
}

extension EnvironmentValues {
    @Entry var botTurn: BotTurn?
}

/// Visible notch windows can outlive the app-wide visibility signal. Align
/// their short turns to the 30 Hz grid and explicitly schedule the final pose.
extension BotTurn {
    func nextFrame(after date: Date) -> Date? {
        let time = elapsed(at: date)
        if time < 0 { return start }
        if time >= Self.duration {
            guard repeats else { return nil }
            return date.addingTimeInterval(Self.interval - time + 1.0 / 30)
        }
        let tick = (date.timeIntervalSinceReferenceDate * 30).rounded(.down) + 1
        let next = Date(timeIntervalSinceReferenceDate: tick / 30)
        return min(next, date.addingTimeInterval(Self.duration - time + 0.0001))
    }
}

/// Only a deliberate hover starts a turn. A pointer passing across rows creates
/// no animation, and leaving early cancels the pending greeting.
struct BotGreeting: ViewModifier {
    let eligible: Bool
    let hovered: Bool
    let id: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dockHostVisible) private var visible
    @State private var greeting: BotTurn?

    func body(content: Content) -> some View {
        let enabled = eligible && isEnabled && visible && DockMotion.isEnabled(reduceMotion: reduceMotion)
        content
            .transformEnvironment(\.botTurn) { turn in
                if enabled, let greeting { turn = greeting }
            }
            .overlay {
                if hovered && enabled {
                    Color.clear.allowsHitTesting(false).task(id: id) {
                        // Let the short wave finish before a sustained hover starts a turn.
                        try? await Task.sleep(for: .milliseconds(1500))
                        guard !Task.isCancelled else { return }
                        let now = Date.now
                        if let greeting, greeting.elapsed(at: now) < BotTurn.duration { return }
                        greeting = BotTurn(start: now, repeats: false)
                    }
                }
            }
            .onChange(of: enabled) { _, enabled in
                if !enabled { greeting = nil }
            }
    }
}

/// Avatar rendering with Bot Mode's fallback behavior: the profile's stored
/// asset when Hermes has one, otherwise a deterministic role mark derived from
/// the Bot's profile ID so the same Bot always looks the same.
struct BotAvatarView: View {
    let bot: BotSummary
    let imageData: Data?
    var size: CGFloat = 28
    var animated = true
    /// Lets a working ring move even when the face itself uses a still pose.
    var animatesToolRing = false
    var mood: BotMood?
    /// Overrides the Bot's live busy state; a busy Herm face shows the tool ring.
    var orbits: Bool?
    /// Off when a wrapper already drives the pose (the chat's working Bot).
    var statusMotion = true
    var live = false
    @Environment(\.dockBotIndicatorFrame) private var indicatorFrame
    @Environment(\.dockWorkspaceScale) private var workspaceScale
    @Environment(\.botActivityPresentation) private var activityPresentation
    @Environment(\.botActivity) private var activity
    @ObservedObject private var appearanceStore = BotAppearanceStore.shared
    @State private var hovering = false
    /// Set by the first hover, so leaving the avatar never cuts a gesture short.
    @State private var wasHovered = false

    /// Follows the interface scale like text and icons.
    private var points: CGFloat { DockWorkspaceScale.points(size, scale: workspaceScale) }

    private var status: BotMood {
        if let mood { return mood }
        if bot.isHidden { return .sleepy }
        if let orbits { return orbits ? .tool : .idle }
        // A static tab or picker thumbnail can belong to a different gateway than the surrounding board.
        if !animated && !animatesToolRing { return .idle }
        return (activityPresentation?.board ?? activity)?.mood(for: bot.id) ?? (bot.isWorkingNow ? .tool : .idle)
    }

    var body: some View {
        let herm = Self.showsHermFace(imageData, id: bot.id)
        let status = status
        let appearance = appearanceStore.appearance(for: bot.id)
        let tracks = herm && appearance.tracksPointer(in: status)
        let hover = animated && !bot.isHidden
        let face = BotAvatarPresentation.face(
            for: status, hovered: hovering && !tracks && hover, animated: animated, hidden: bot.isHidden)
        let nativeRing = animatesToolRing && herm && face == .tool
        // A list full of resting faces shows plain bitmaps. The gesture and motion
        // modifiers, and the face's Canvas, mount once there is something to animate.
        let rests =
            herm && face == .idle && !hovering && !wasHovered && size <= BotStillFace.maximumSize
            && indicatorFrame == nil && !(animated && appearance.idle) && !bot.isHidden
        Group {
            if rests {
                BotStillFace(bot: bot, size: points)
            } else {
                animatedAvatar(
                    herm: herm, status: status, face: face, appearance: appearance, tracks: tracks, hover: hover,
                    nativeRing: nativeRing)
            }
        }
        .contentShape(Rectangle())
        .onHover {
            hovering = hover && $0
            if hovering { wasHovered = true }
        }
        .opacity(bot.isHidden ? 0.45 : 1)
    }

    private func animatedAvatar(
        herm: Bool, status: BotMood, face: BotMood, appearance: BotAppearance, tracks: Bool, hover: Bool,
        nativeRing: Bool
    ) -> some View {
        Group {
            if let indicatorFrame {
                canvas(
                    herm: herm, mood: face, frame: indicatorFrame, showsToolRing: !nativeRing, appearance: appearance)
            } else {
                standalone(herm: herm, mood: face, showsToolRing: !nativeRing, appearance: appearance)
                    .botStatusMotion(
                        statusMotion && animated ? BotStatusMotion(mood: face) : .resting, size: points, live: live,
                        profileID: bot.id, mood: face)
            }
        }
        .overlay {
            if nativeRing {
                DockLayerMotion(kind: .botToolRing(avatarSize: points), color: .dockAccent)
                    .frame(width: points * 1.2, height: points * 1.2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .modifier(
            BotGreeting(
                eligible: hover && herm && !tracks && appearance.spins && statusMotion && status == .idle
                    && size >= 28
                    && indicatorFrame == nil,
                hovered: hovering, id: bot.id)
        )
        .modifier(
            BotHoverReaction(
                id: bot.id, size: points, mood: status, enabled: hover && size >= 20 && (status != .idle || !tracks),
                intensity: appearance.motion, hovered: hovering)
        )
    }

    private func canvas(
        herm: Bool, mood: BotMood, frame: DockBotIndicatorFrame, showsToolRing: Bool, appearance: BotAppearance
    ) -> some View {
        let pose = frame.face(
            id: bot.id, busy: mood.moves, animated: animated, idle: herm && mood == .idle && appearance.idle)
        let artwork = DockBotOrbitCanvas(
            id: bot.faceSeed, image: herm ? nil : imageData.flatMap(BotAvatarImages.image), size: points, mood: mood,
            pose: pose,
            showsToolRing: showsToolRing,
            accessory: appearance.accessory(for: bot), appearance: appearance,
            tracksPointer: animated && herm && !bot.isHidden
                && indicatorFrame?.moves != false)
        let motion =
            statusMotion && pose.t != 0
            ? BotStatusMotion(mood: mood) : .resting
        return motion.pose(at: pose.t).adjusted(appearance.motion).applied(to: artwork, size: points)
    }

    @ViewBuilder private func standalone(herm: Bool, mood: BotMood, showsToolRing: Bool, appearance: BotAppearance)
        -> some View
    {
        if !herm, let imageData, let image = BotAvatarImages.image(imageData) {
            BotLiveImage(image: image, id: bot.id, size: points, busy: mood.moves, animated: animated)
                .frame(width: points, height: points)
                .clipShape(RoundedRectangle(cornerRadius: points * 0.28, style: .continuous))
        } else {
            BotFaceMark(
                id: bot.faceSeed, size: points, animated: animated, mood: mood, showsToolRing: showsToolRing,
                accessory: appearance.accessory(for: bot), source: .profile(bot.id))
        }
    }

    private struct FaceAsset: Hashable {
        let id: String
        let bytes: Data
    }

    @MainActor private static var hermFaces = BotAvatarCache<FaceAsset, Bool>(
        countLimit: 128, byteLimit: 8 * 1_024 * 1_024)

    /// Herm faces are recognized by content, not Hermes' `custom` flag, so an
    /// upload replaced by Generate Avatars animates immediately.
    @MainActor static func showsHermFace(_ data: Data?, id: String) -> Bool {
        data.map { isHermFace($0, id: id) } ?? true
    }

    /// "Populate avatars" saved frozen `BotFaceMark` PNGs to Hermes; draw those
    /// live instead. Anything else (uploads, generated art) stays an image.
    @MainActor private static func isHermFace(_ data: Data, id: String) -> Bool {
        let asset = FaceAsset(id: id, bytes: data)
        if let cached = hermFaces[asset] { return cached }
        let match = matchesHermFace(data, id: id)
        hermFaces.insert(match, for: asset, cost: data.count)
        return match
    }

    /// A generated PNG can outlive its profile's accessory selection.
    @MainActor static func matchesHermFace(_ data: Data, id: String) -> Bool {
        guard let stored = NSBitmapImageRep(data: data), stored.pixelsWide == 160, stored.pixelsHigh == 160 else {
            return false
        }
        func matchesRender(_ image: CGImage?) -> Bool {
            image.map { matches(stored, NSBitmapImageRep(cgImage: $0)) } ?? false
        }
        func matchesRounded(
            _ design: HermFaceGenes.Design, includingPlain: Bool = true, appearances: [BotAppearance] = [.herm]
        ) -> Bool {
            appearances.contains { appearance in
                // Blink is checked first and renders the same PNG for every accessory.
                let accessories = appearance == .scout ? [.none] : HermFaceAccessory.allCases
                return accessories.contains { accessory in
                    (includingPlain || accessory != .none)
                        && matchesRender(
                            BotFaceMark.still(id: id, design: design, accessory: accessory, appearance: appearance)
                                .cgImage)
                }
            }
        }
        // Generated faces are saved in the agent's appearance; older designs predate appearances.
        if matchesRounded(.current, appearances: BotAppearance.allCases) { return true }
        if matchesRounded(.tinted, includingPlain: false) { return true }
        let changedBody = HermFaceGenes(id: id).body != HermFaceGenes(id: id, design: .rounded).body
        if matchesRounded(.rounded, includingPlain: changedBody) { return true }
        return matchesRender(BotFaceMark.still(id: id, design: .geometric).cgImage)
            || matchesRender(BotFaceMark.still(id: id, design: .classic).cgImage)
            || matchesRender(
                BotFaceMark.still(id: id, theme: .glass, legacyIdentityHue: true, design: .classic).cgImage)
            || matchesRender(BotFaceMark.still(id: id, theme: .glass, originalColors: true, design: .classic).cgImage)
            || matchesRender(BotFaceMark.still(id: id, legacy: true).cgImage)
    }

    private static func matches(_ stored: NSBitmapImageRep, _ fresh: NSBitmapImageRep) -> Bool {
        // Sparse grid with an edge-pixel allowance: antialiasing and color
        // management differ slightly between the saved PNG and a fresh render.
        var misses = 0
        for y in stride(from: 4, to: 160, by: 8) {
            for x in stride(from: 4, to: 160, by: 8) {
                guard let a = stored.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                    let b = fresh.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
                else { return false }
                let delta = max(
                    abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent),
                    abs(a.blueComponent - b.blueComponent), abs(a.alphaComponent - b.alphaComponent))
                if delta > 0.08 { misses += 1 }
            }
        }
        return misses <= 12
    }
}

/// A resting Herm face as a cached bitmap. Each live `Canvas` keeps its own render surface,
/// and those surfaces stall the main thread on every frame of a scrolling list.
struct BotStillFace: View {
    /// Larger faces appear one at a time and would crowd the lists out of the cache.
    static let maximumSize: CGFloat = 48

    let bot: BotSummary
    let size: CGFloat
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var scheme
    @DockChromeTheme private var chrome
    @ObservedObject private var appearances = BotAppearanceStore.shared
    @ObservedObject private var themes = DockThemeStore.shared

    var body: some View {
        if let image = face {
            Image(decorative: image, scale: displayScale)
                .resizable()
                .frame(width: size * 1.4, height: size * 1.4)
                .frame(width: size, height: size)
        } else {
            BotFaceMark(
                id: bot.faceSeed, size: size, accessory: appearance.accessory(for: bot), source: .profile(bot.id))
        }
    }

    private var appearance: BotAppearance { appearances.appearance(for: bot.id) }

    private struct Key: Hashable {
        let seed: String
        let appearance: BotAppearance
        let accessory: HermFaceAccessory
        let theme: DockThemeID
        let ink: DockThemeID
        let scheme: ColorScheme
        let size: CGFloat
        let scale: CGFloat
    }
    private static var faces = BotAvatarCache<Key, CGImage>(countLimit: 256, byteLimit: 8 * 1024 * 1024)

    private var face: CGImage? {
        let key = Key(
            seed: bot.faceSeed, appearance: appearance, accessory: appearance.accessory(for: bot),
            theme: themes.selectedThemeID, ink: chrome, scheme: scheme, size: size, scale: displayScale)
        if let cached = Self.faces[key] { return cached }
        let renderer = ImageRenderer(
            content: Canvas { context, _ in
                context.translateBy(x: size * 0.2, y: size * 0.2)
                BotFaceMark.draw(
                    in: &context, id: key.seed, size: size, mood: .idle, pose: .rest, theme: key.theme,
                    ink: key.ink, accessory: key.accessory, appearance: key.appearance)
            }.frame(width: size * 1.4, height: size * 1.4).environment(\.colorScheme, scheme))
        renderer.scale = displayScale
        guard let image = renderer.cgImage else { return nil }
        Self.faces.insert(image, for: key, cost: image.bytesPerRow * image.height)
        return image
    }
}

/// Gentle waiting motion and short reactions to canonical activity updates.
struct BotWorkingPose {
    var lift: CGFloat = 0
    var reach: CGFloat = 0
    var rotation: Double = 0
    var scaleX: CGFloat = 1
    var scaleY: CGFloat = 1

    static let rest = BotWorkingPose()
    static let stridePeriod: TimeInterval = 2.8
    static let strideDuration: TimeInterval = 1.2
    static let reactionCount = BotGesture.allCases.count
    static let reactionDuration: TimeInterval = 1.2

    static func stridePhase(at elapsed: TimeInterval) -> Double {
        min(max(0, elapsed).truncatingRemainder(dividingBy: stridePeriod) / strideDuration, 1)
    }

    static func at(_ elapsed: TimeInterval) -> BotWorkingPose {
        let phase = stridePhase(at: elapsed)
        let wave = pow(sin(phase * .pi), 2)
        let lean = -sin(phase * .pi * 2) * wave
        return BotWorkingPose(
            lift: wave * 0.4, reach: lean * 0.09, rotation: lean * 7,
            scaleX: 1 - wave * 0.005, scaleY: 1 + wave * 0.005)
    }

    /// A bounded one-shot: adjacent activity changes always choose a different gesture.
    static func reaction(at elapsed: TimeInterval, variation: Int, from start: BotWorkingPose = .rest) -> BotWorkingPose
    {
        guard elapsed >= 0, elapsed < reactionDuration else { return .rest }
        let anticipation = pow(sin(min(elapsed / 0.16, 1) * .pi), 2)
        let flight = min(max((elapsed - 0.16) / 0.68, 0), 1)
        let arc = pow(sin(flight * .pi), 2)
        let landing = pow(sin(min(max((elapsed - 0.84) / 0.36, 0), 1) * .pi), 2)
        let squash = anticipation * 0.018 + landing * 0.012
        let sway = sin(flight * .pi * 2) * arc
        var pose: BotWorkingPose
        switch BotGesture(rawValue: variation % reactionCount) ?? .sway {
        case .reachLeft:
            pose = BotWorkingPose(lift: arc, reach: -arc * 0.14, rotation: -14 * arc)
        case .sway:
            pose = BotWorkingPose(lift: arc * 0.7, reach: sway * 0.15, rotation: sway * 18)
        case .reachRight:
            pose = BotWorkingPose(lift: arc * 0.9, reach: arc * 0.14, rotation: 16 * arc)
        case .doubleNod:
            let nod = arc * pow(sin(flight * .pi * 2), 2)
            pose = BotWorkingPose(lift: arc * 0.22, rotation: nod * 6, scaleX: 1 + nod * 0.01, scaleY: 1 - nod * 0.01)
        case .peek:
            // Peek sideways, hold the lean, then ease back.
            let peek = 1 - pow(cos(flight * .pi), 6)
            pose = BotWorkingPose(lift: peek * 0.12, reach: peek * 0.13, rotation: -peek * 11)
        case .skip:
            // A straight hop followed by a smaller skip.
            let hop = pow(sin(flight * .pi * 2), 2)
            pose = BotWorkingPose(lift: hop * (flight < 0.5 ? 0.85 : 0.4), rotation: -sway * 8)
        case .scan:
            // Read across the line, banking against the direction of travel.
            let sweep = -sin(flight * 2 * .pi) * sin(flight * .pi)
            pose = BotWorkingPose(lift: arc * 0.2, reach: sweep * 0.19, rotation: -sweep * 13)
        case .type:
            let taps = pow(sin(flight * 3 * .pi), 2)
            pose = BotWorkingPose(
                lift: taps * 0.34, reach: sway * 0.07, rotation: taps * cos(flight * 3 * .pi) * 13,
                scaleX: 1 - taps * 0.01, scaleY: 1 + taps * 0.01)
        case .gather:
            let squeeze = pow(sin(.pi * min(1, flight * 1.5)), 2)
            let rebound = pow(sin(.pi * max(0, flight * 3 - 2)), 2)
            pose = BotWorkingPose(
                lift: rebound * 0.42, rotation: -squeeze * 8,
                scaleX: 1 - squeeze * 0.02, scaleY: 1 + squeeze * 0.02)
        case .ponder:
            let hold = 1 - pow(cos(flight * .pi), 8)
            pose = BotWorkingPose(lift: arc * 0.44, reach: -hold * 0.065, rotation: -hold * 14)
        case .wave:
            pose = BotWorkingPose(
                lift: arc * 0.6, reach: arc * 0.055, rotation: sin(flight * 4 * .pi) * sin(flight * .pi) * 16)
        }
        pose.scaleX += squash
        pose.scaleY -= squash
        // A new event can interrupt a hop; blend from the pose already on screen.
        let p = min(elapsed / 0.16, 1)
        let blend = p * p * (3 - 2 * p)
        return BotWorkingPose(
            lift: start.lift + (pose.lift - start.lift) * blend,
            reach: start.reach + (pose.reach - start.reach) * blend,
            rotation: start.rotation + (pose.rotation - start.rotation) * blend,
            scaleX: start.scaleX + (pose.scaleX - start.scaleX) * blend,
            scaleY: start.scaleY + (pose.scaleY - start.scaleY) * blend
        )
    }
}

/// The avatar has a fixed layout footprint while its render layer moves.
struct BotWorkingAvatarView: View {
    let bot: BotSummary
    let imageData: Data?
    var size: CGFloat = 40
    var activity = BotChatActivity()
    @ObservedObject private var appearanceStore = BotAppearanceStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dockHostVisible) private var hostVisible
    @Environment(\.dockWorkspaceScale) private var workspaceScale
    @State private var reaction: UUID?
    @State private var activityIcon: Ph = .brain
    @State private var showsActivity = false
    @State private var hovering = false

    private var moves: Bool {
        hostVisible && !reduceMotion && !bot.isHidden
    }

    var body: some View {
        let points = DockWorkspaceScale.points(size, scale: workspaceScale)
        let appearance = appearanceStore.appearance(for: bot.id)
        let working = BotStatusMotion(mood: activity.mood) == .working
        BotWorkingAvatarLayer(
            avatar: BotAvatarView(
                bot: bot, imageData: imageData, size: size, animated: !bot.isHidden, animatesToolRing: true,
                mood: activity.mood, statusMotion: false),
            size: points, activity: activity, engaged: moves
        )
        .modifier(
            BotHoverReaction(
                id: bot.id, size: points, mood: activity.mood, enabled: !bot.isHidden,
                intensity: appearance.motion, hovered: hovering)
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .background {
            DockLayerMotion(kind: .botStride, color: .dockAccent, paused: !moves || !working || showsActivity)
                .padding(.bottom, -points * 0.15)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .overlay {
            DockIcon(activityIcon, size: 12, color: .dockAccent)
                .dockPadding(3)
                .background(Circle().fill(Color.dockSurface).shadow(color: .black.opacity(0.18), radius: 1.5, y: 0.5))
                .overlay(Circle().stroke(Color.dockBorderStrong, lineWidth: 0.75))
                .offset(x: points * 0.3, y: -points * 0.3)
                .opacity(moves && working && showsActivity ? 1 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .environment(\.dockBotIndicatorFrame, nil)
        .onChange(of: activity) { previous, next in
            guard moves, let change = next.change(since: previous) else {
                showsActivity = false
                return
            }
            activityIcon = change.icon
            showsActivity = true
            reaction = UUID()
        }
        .onChange(of: moves) { _, enabled in
            if !enabled { showsActivity = false }
        }
        .task(id: reaction) {
            guard reaction != nil else { return }
            try? await Task.sleep(for: .seconds(BotWorkingPose.reactionDuration))
            if !Task.isCancelled {
                withAnimation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.16)) {
                    showsActivity = false
                }
            }
        }
    }
}

/// Idle motion for a Bot mascot, as fractions of the avatar size. Each Bot gets
/// its own phase so a roster never blinks in unison; busy Bots bounce faster
/// and dart their eyes like they are reading.
struct BotFacePose {
    var bob: CGFloat = 0
    var blink: CGFloat = 1
    var look: CGSize = .zero
    /// Clock for the blob's body wobble; 0 is the still pose saved as a PNG.
    var t: Double = 0

    static let rest = BotFacePose()

    static func at(_ t: Double, busy: Bool) -> BotFacePose {
        let blinkPeriod = busy ? 2.7 : 4.3
        let tb = t.truncatingRemainder(dividingBy: blinkPeriod)
        let blink = tb < 0.16 ? max(0.1, CGFloat(abs(tb - 0.08) / 0.08)) : 1
        let bob = CGFloat(sin(t * (busy ? 7 : 1.8))) * (busy ? 0.03 : 0.018)
        let look =
            busy
            ? CGSize(width: sin(t * 2.4) * 0.028, height: -0.012)
            : CGSize(width: CGFloat(sin(t * 0.6)) * 0.025, height: CGFloat(sin(t * 0.43)) * 0.012)
        return BotFacePose(bob: bob, blink: blink, look: look, t: t)
    }
}

/// Drives busy faces and optional idle expressions. Idle faces default to still:
/// one 15fps timeline per visible avatar made every list scroll heavy. Busy
/// faces take every other tick of the shared clock. Paused under Reduce Motion.
struct BotMotion<Content: View>: View {
    let id: String
    let size: CGFloat
    let animated: Bool
    let busy: Bool
    var idle = false
    var allowTurn = true
    @ViewBuilder let content: (BotFacePose, Double) -> Content
    @Environment(\.botTurn) private var turn
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.dockHostVisible) private var hostVisible

    var body: some View {
        let moving = hostVisible && !reduceMotion
        if let turn, moving, allowTurn {
            BotTurningFace(turn: turn) { angle in
                expression(moving: animated && (busy || idle), angle: angle)
            }
        } else {
            expression(moving: moving && animated && (busy || idle), angle: 0)
        }
    }

    @ViewBuilder private func expression(moving: Bool, angle: Double) -> some View {
        if moving {
            let phase = Double(BotAvatarPresentation.seed(for: id) % 1000) / 100
            BotFaceTimeline(size: size, rate: busy ? 15 : 10) { context in
                content(.at(context.date.timeIntervalSinceReferenceDate + phase, busy: busy), angle)
            }
        } else {
            content(.rest, angle)
        }
    }
}

/// Playback belongs to the artwork so pointer tracking can end mid-turn.
/// Sample wall time after each wake to skip missed frames without a catch-up burst.
private struct BotTurningFace<Content: View>: View {
    let turn: BotTurn
    @ViewBuilder let content: (Double) -> Content
    @State private var angle = 0.0

    var body: some View {
        content(angle)
            .task(id: turn) {
                while !Task.isCancelled {
                    let now = Date.now
                    angle = turn.angle(at: now)
                    guard let next = turn.nextFrame(after: now) else { break }
                    do { try await Task.sleep(for: .seconds(next.timeIntervalSince(now))) } catch { return }
                }
            }
    }
}

/// An uploaded avatar can't blink, so it breathes: a slow zoom inside the
/// clip, quicker while the Bot is working.
private struct BotLiveImage: View {
    let image: NSImage
    let id: String
    let size: CGFloat
    let busy: Bool
    let animated: Bool
    @Environment(\.botExpressionLoops) private var loops

    var body: some View {
        if loops, animated, busy {
            BotExpressionLoop(contents: image, frames: 1, id: id).frame(width: size, height: size)
        } else {
            BotMotion(id: id, size: size, animated: animated, busy: busy) { pose, _ in
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .scaleEffect(1.03 + pose.bob)
                    .clipped()
            }
        }
    }
}

/// The Bots working together in one row: they take turns, the one whose
/// turn it is bobs with a typing bubble, and a star arcs to the next. A
/// finished lead stays in the row, dimmed and out of the rotation.
struct BotHuddle: View {
    let lead: BotSummary
    let partners: [BotSummary]
    var avatars: [String: Data] = [:]
    var leadDone = false
    /// Matches `BotWorkingAvatarView`, so the lead keeps its size and spot
    /// whether or not other Bots are working.
    var leadSize: CGFloat = 40
    var size: CGFloat = 26
    /// Set while the lead is the one running the turn: it then reacts to
    /// each new step exactly like the solo loading avatar.
    var leadActivity: BotChatActivity? = nil
    var partnerMoods: [String: BotMood] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dockWorkspaceScale) private var workspaceScale

    /// What each Bot is doing, keyed by Bot id, shown in its thought bubble.
    var lines: [String: String] = [:]

    private static let gap: CGFloat = 8
    /// Room above the avatars for the thought bubble.
    private static let headroom: CGFloat = 18
    /// Centers the lead in the same 56pt slot `SignalTrace` uses.
    private var inset: CGFloat { (SignalTrace.size - leadSize) / 2 }
    private var height: CGFloat { SignalTrace.size }
    private var headroom: CGFloat { partners.isEmpty ? 0 : Self.headroom }

    /// Space left of the lead, so text stacked under the huddle lines up with it.
    static let leadInset: CGFloat = (SignalTrace.size - 40) / 2

    var body: some View {
        let moves = !reduceMotion && DockThemeStyle.current.animates
        let layout = DockBotHuddleLayout(
            partnerCount: partners.count, leadDone: leadDone, leadSize: leadSize, partnerSize: size)
        let members = members(layout: layout)
        // Pause the schedule in place so the lead keeps its native view when partners join.
        let needsClock = !partners.isEmpty || (!leadDone && leadActivity == nil)
        let joining: Animation? = moves ? .spring(response: 0.45, dampingFraction: 0.7) : nil
        // The window lays out only these empty slots. The faces and bubbles tick in the host above them.
        row {
            slot(leadSize)
            ForEach(partners) { _ in slot(size) }
        }
        .animation(joining, value: partners.map(\.id))
        .fixedSize()
        .overlay {
            BotFaceHost(size: nil, isInteractive: true) {
                DockBotFrameClock(isActive: needsClock) { frame in
                    let turn = layout.turn(at: frame)
                    members
                        .environment(\.dockBotIndicatorFrame, frame)
                        .overlay(alignment: .topLeading) {
                            Canvas { ctx, _ in
                                sparks(
                                    ctx, active: turn.active, next: turn.next, phase: turn.phase,
                                    centers: layout.centers)
                            }
                            .frame(height: height + headroom)
                            .allowsHitTesting(false)
                        }
                }
                .animation(joining, value: partners.map(\.id))
                .fixedSize()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .accessibilityHidden(true)
    }

    private func slot(_ size: CGFloat) -> some View {
        let side = DockWorkspaceScale.points(size, scale: workspaceScale)
        return Color.clear.frame(width: side, height: side)
    }

    private func members(layout: DockBotHuddleLayout) -> some View {
        row {
            DockBotFrameReader { frame in
                let turn = layout.turn(at: frame)
                member(lead, index: 0, size: leadSize, active: turn.active, phase: turn.phase)
            }
            ForEach(Array(partners.enumerated()), id: \.element.id) { index, bot in
                DockBotFrameReader { frame in
                    let turn = layout.turn(at: frame)
                    member(bot, index: index + 1, size: size, active: turn.active, phase: turn.phase)
                }
                .transition(
                    .asymmetric(
                        insertion: .scale(scale: 0.2, anchor: .bottom).combined(with: .opacity).combined(
                            with: .offset(y: 8)),
                        removal: .scale(scale: 0.1).combined(with: .opacity).combined(with: .offset(y: -10))))
            }
        }
    }

    private func row(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .bottom, spacing: Self.gap, content: content)
            .dockPadding(.leading, inset)
            .dockPadding(.trailing, inset)
            .dockPadding(.bottom, inset)
            .frame(height: height, alignment: .bottom)
            .dockPadding(.top, headroom)
    }

    /// Top of a member's avatar, in the huddle's coordinates.
    private func top(_ index: Int) -> CGFloat {
        headroom + height - inset - (index == 0 ? leadSize : size) + 3
    }

    /// The bubble bursts into three sparks that drift to the next speaker.
    private func sparks(_ ctx: GraphicsContext, active: Int, next: Int, phase: Double, centers xs: [CGFloat]) {
        guard active >= 0, active != next, phase > ThoughtBubbleTiming.burst else { return }
        let t = (phase - ThoughtBubbleTiming.burst) / (1 - ThoughtBubbleTiming.burst)
        let accent = DockAccentColor.identity(for: (next == 0 ? lead : partners[next - 1]).id).fill
        for k in 0..<3 {
            let e = 1 - pow(1 - max(0, min(1, t * 1.25 - Double(k) * 0.12)), 2)
            let flight = arc(
                from: CGPoint(x: xs[active], y: top(active)), to: CGPoint(x: xs[next], y: top(next)),
                lift: 6 + CGFloat(k) * 5)
            let p = flight.point(e)
            let d: CGFloat = 4.5 - CGFloat(k) * 0.8
            var dot = ctx
            dot.opacity = e < 1 ? 1 - e * 0.4 : 0
            dot.fill(
                Path(ellipseIn: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)),
                with: .color(accent))
        }
    }

    private func member(_ bot: BotSummary, index: Int, size: CGFloat, active: Int, phase: Double) -> some View {
        let talking = index == active
        let dimmed = index == 0 && leadDone
        // A quick hop as the bubble appears.
        let bob = talking && phase < 0.3 ? -3 * sin(.pi * phase / 0.3) : 0
        let scale = talking ? ThoughtBubbleTiming.scale(phase) : 0
        return Group {
            if index == 0, !leadDone, let leadActivity {
                BotWorkingAvatarView(
                    bot: bot, imageData: avatars[bot.id], size: size,
                    activity: leadActivity
                )
                .id(bot.id)
            } else {
                BotAvatarView(
                    bot: bot, imageData: avatars[bot.id], size: size, animated: !dimmed,
                    mood: dimmed ? .idle : partnerMoods[bot.id] ?? (talking ? .replying : .tool), orbits: false)
            }
        }
        .opacity(dimmed ? 0.45 : 1)
        .saturation(dimmed ? 0.5 : 1)
        .offset(y: bob)
        .overlay(alignment: .top) {
            if scale > 0 {
                // Every bubble floats at the same height, above the lead's head;
                // a shorter Bot gets a longer tail.
                ThoughtBubble(
                    text: ThoughtBubbleTiming.typed(lines[bot.id].map(ThoughtBubbleTiming.short), phase: phase),
                    tail: (index == 0 ? 0 : leadSize - size) + 4
                )
                .fixedSize()
                .scaleEffect(scale, anchor: .bottomLeading)
                .opacity(min(1, scale * 1.5))
                .frame(width: 0, height: 0, alignment: .bottomLeading)
                .offset(x: -9, y: -2)
                .frame(width: 0, height: 0)
            }
        }
        .zIndex(talking ? 1 : 0)
    }

    private func arc(from a: CGPoint, to b: CGPoint, lift: CGFloat = 10) -> (path: Path, point: (Double) -> CGPoint) {
        let control = CGPoint(x: (a.x + b.x) / 2, y: min(a.y, b.y) - lift - abs(b.x - a.x) * 0.15)
        var path = Path()
        path.move(to: a)
        path.addQuadCurve(to: b, control: control)
        return (
            path,
            { t in
                let u = 1 - t
                return CGPoint(
                    x: u * u * a.x + 2 * u * t * control.x + t * t * b.x,
                    y: u * u * a.y + 2 * u * t * control.y + t * t * b.y)
            }
        )
    }
}

/// A Bot's thought: a small bubble trailing two dots down to its head.
private struct ThoughtBubble: View {
    let text: String
    let tail: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(text)
                .dockFont(.compactStatus, weight: .medium)
                .foregroundStyle(Color.dockPrimaryText)
                .lineLimit(1)
                .dockPadding(.horizontal, 7).dockPadding(.vertical, 3)
                .background(Capsule().fill(Color.dockSurface).shadow(color: .black.opacity(0.18), radius: 2, y: 1))
                .overlay(Capsule().stroke(Color.dockBorderStrong, lineWidth: 0.75))
            // The tail's dots shrink toward the Bot it belongs to.
            ForEach([3.5, 2.2].prefix(tail > 10 ? 2 : 1), id: \.self) { d in
                Circle().fill(Color.dockSurface)
                    .overlay(Circle().stroke(Color.dockBorderStrong, lineWidth: 0.6))
                    .frame(width: d, height: d)
                    .dockPadding(.leading, d == 3.5 ? 5 : 8)
                    .dockPadding(.top, tail > 10 ? 2.5 : 1)
            }
        }
        .frame(height: 16 + tail, alignment: .top)
    }
}

/// Timing of one 2.6s huddle turn: the bubble pops in, types, holds, then
/// bursts into sparks bound for the next speaker.
enum ThoughtBubbleTiming {
    static let burst = 0.86

    static func scale(_ phase: Double) -> Double {
        if phase < 0.06 || phase > 0.9 { return 0 }
        if phase > 0.82 { return (0.9 - phase) / 0.08 }
        let t = min(1, (phase - 0.06) / 0.12)
        // Ease out with a small overshoot, like a spring.
        return 1 + 2.7 * pow(t - 1, 3) + 1.7 * pow(t - 1, 2)
    }

    /// `text` typed out over the turn; a Bot with no known step shows
    /// "thinking" dots instead.
    static func typed(_ text: String?, phase: Double) -> String {
        guard let text, !text.isEmpty else {
            return String(repeating: "•", count: 1 + Int(phase * 9) % 3).padding(
                toLength: 3, withPad: " ", startingAt: 0)
        }
        let shown = Int(max(0, phase - 0.1) * DockBotHuddleLayout.turnLength / 0.03)
        return String(text.prefix(max(1, shown)))
    }

    /// The step's headline: "Running a command · git status" thinks "Running a command".
    static func short(_ step: String) -> String {
        let head = step.components(separatedBy: " · ").first ?? step
        return head.count > 30 ? head.prefix(29) + "…" : head
    }
}

/// A Herm face: a seeded body, eyes and expression for every state Hermes
/// reports (see `HermFace.swift`). `animated` runs the clock while the state
/// moves; leave it off for still renders.
struct BotFaceMark: View {
    enum AppearanceSource {
        /// The face ID is the profile ID unless a caller supplies a separate identity.
        case automatic
        /// A worker ID or display name must never select an unrelated profile's appearance.
        case profile(String?)
        case preview(BotAppearance)
    }

    let id: String
    var size: CGFloat = 160
    var animated = false
    var busy = false
    /// Overrides the busy/idle state.
    var mood: BotMood?
    /// Live faces follow the app skin; previews pass the skin they show.
    var theme: DockThemeID?
    var showsToolRing = true
    var accessory: HermFaceAccessory = .none
    var source: AppearanceSource = .automatic
    /// Draws another identity's traits while `id` keeps its own motion phase.
    var faceSeed: String?
    @ObservedObject var appearanceStore = BotAppearanceStore.shared
    @ObservedObject private var themeStore = DockThemeStore.shared
    @DockChromeTheme private var chrome
    @Environment(\.botExpressionLoops) private var loops
    @Environment(\.dockHostVisible) private var hostVisible
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var scheme

    private var resolvedAppearance: BotAppearance {
        switch source {
        case .automatic: appearanceStore.appearance(for: id)
        case .profile(let profileID): appearanceStore.appearance(for: profileID)
        case .preview(let preset): preset
        }
    }

    var body: some View {
        let appearance = resolvedAppearance
        // The skin colors the face; the chrome under it inks the outline (a preview's own skin inks itself).
        let ink = theme ?? chrome
        let theme = theme ?? themeStore.selectedThemeID
        let mood = self.mood ?? (busy ? .tool : .idle)
        let strip = BotExpressionStrip(
            seed: faceSeed ?? id, appearance: appearance, accessory: accessory, mood: mood, theme: theme, ink: ink,
            scheme: scheme, size: size, scale: displayScale)
        if loops, animated, mood.moves, !showsToolRing, size <= BotStillFace.maximumSize,
            hostVisible, !reduceMotion, let image = strip.image
        {
            BotExpressionLoop(contents: image, frames: BotExpressionStrip.frames, id: id)
                .frame(width: strip.side, height: strip.side)
                .frame(width: size, height: size)
        } else {
            live(mood: mood, appearance: appearance, theme: theme, ink: ink)
        }
    }

    private func live(mood: BotMood, appearance: BotAppearance, theme: DockThemeID, ink: DockThemeID) -> some View {
        let genes = HermFaceGenes(id: faceSeed ?? id)
        return BotPointerTracking(enabled: animated && !loops && appearance.tracksPointer(in: mood), size: size) {
            pointer in
            BotMotion(
                id: id, size: size, animated: animated, busy: mood.moves, idle: mood == .idle && appearance.idle,
                allowTurn: appearance.spins
            ) { pose, angle in
                Canvas { ctx, _ in
                    ctx.translateBy(x: size * 0.2, y: size * 0.2)
                    Self.draw(
                        in: &ctx, id: id, size: size, mood: mood, pose: pose, theme: theme, ink: ink,
                        showsToolRing: showsToolRing, accessory: accessory, turnAngle: angle, appearance: appearance,
                        pointer: pointer, genes: genes)
                }
                .frame(width: size * 1.4, height: size * 1.4)
            }
            .frame(width: size, height: size)
        }
    }

    /// The still, skin-neutral 160px PNG saved to Hermes in the agent's appearance;
    /// `matchesHermFace` recognizes it.
    @MainActor static func png(
        id: String, accessory: HermFaceAccessory = .none, appearance: BotAppearance = .herm
    ) -> Data? {
        guard let tiff = still(id: id, accessory: accessory, appearance: appearance).nsImage?.tiffRepresentation
        else { return nil }
        return NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    }

    @MainActor static func still(
        id: String, legacy: Bool = false, theme: DockThemeID? = nil, originalColors: Bool = false,
        legacyIdentityHue: Bool = false, design: HermFaceGenes.Design = .current, accessory: HermFaceAccessory = .none,
        appearance: BotAppearance = .herm
    ) -> ImageRenderer<some View> {
        let renderer = ImageRenderer(
            content: Canvas { ctx, _ in
                if legacy {
                    drawLegacyBlob(in: &ctx, id: id, size: 160)
                } else {
                    draw(
                        in: &ctx, id: id, size: 160, mood: .idle, pose: .rest, theme: theme,
                        originalColors: originalColors, legacyIdentityHue: legacyIdentityHue, accessory: accessory,
                        design: design, appearance: appearance)
                }
            }.frame(width: 160, height: 160))
        renderer.scale = 1
        return renderer
    }
}

/// The seeded traits of the legacy blob, kept to recognize its saved PNGs.
struct BotBlobGenes {
    struct Lobe {
        var amp: Double
        var phase: Double
        var speed: Double
    }

    var lobes: [Lobe]
    var squash: Double
    var eyeSize: CGFloat
    var eyeTall: CGFloat
    var eyeGap: CGFloat
    var eyeY: CGFloat
    var cheeks: Bool
    var mouth: Int

    init(id: String) {
        var random = BotSeededRandom(id: id)
        func next() -> Double { random.next() }
        lobes = (2...4).map { k in
            Lobe(
                amp: (0.025 + next() * 0.035) / Double(k - 1).squareRoot(),
                phase: next() * 2 * .pi,
                speed: (next() < 0.5 ? -1 : 1) * (0.5 + next() * 0.7))
        }
        squash = 0.92 + next() * 0.14
        eyeSize = 0.1 + next() * 0.035
        eyeTall = 1 + next() * 0.35
        eyeGap = 0.1 + next() * 0.08
        eyeY = 0.46 + next() * 0.06
        cheeks = next() < 0.6
        mouth = Int(next() * 3)
    }
}

/// The legacy body outline: a circle bent by three seeded lobes, smoothed
/// with quad curves through the sample midpoints.
struct BotBlobShape: Shape {
    let genes: BotBlobGenes

    func path(in rect: CGRect) -> Path {
        let n = 72
        let points = (0..<n).map { i -> CGPoint in
            let a = Double(i) / Double(n) * 2 * .pi
            var r = 1.0
            for (k, lobe) in genes.lobes.enumerated() {
                r += lobe.amp * cos(Double(k + 2) * a + lobe.phase)
            }
            let ry = 0.4 * r * (sin(a) > 0 ? 0.94 : 1) / genes.squash
            return CGPoint(
                x: rect.midX + rect.width * 0.4 * r * genes.squash * cos(a),
                y: rect.minY + rect.height * (0.54 + ry * sin(a)))
        }
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        var path = Path()
        path.move(to: mid(points[n - 1], points[0]))
        for i in 0..<n {
            path.addQuadCurve(to: mid(points[i], points[(i + 1) % n]), control: points[i])
        }
        path.closeSubpath()
        return path
    }
}

/// A small smile, or an "o" while the Bot is working.
struct BotBlobMouth: Shape {
    let open: Bool

    func path(in r: CGRect) -> Path {
        if open { return Ellipse().path(in: r.insetBy(dx: r.width * 0.2, dy: -r.height * 0.1)) }
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.midX, y: r.maxY * 1.6 - r.minY * 0.6))
        return p
    }
}

/// A four-point sparkle on a Herm face.
struct BotOrbitStar: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.midY)
        let w = r.width / 2
        let k = w * 0.22
        p.move(to: CGPoint(x: c.x, y: c.y - w))
        p.addQuadCurve(to: CGPoint(x: c.x + w, y: c.y), control: CGPoint(x: c.x + k, y: c.y - k))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + w), control: CGPoint(x: c.x + k, y: c.y + k))
        p.addQuadCurve(to: CGPoint(x: c.x - w, y: c.y), control: CGPoint(x: c.x - k, y: c.y + k))
        p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - w), control: CGPoint(x: c.x - k, y: c.y - k))
        p.closeSubpath()
        return p
    }
}
