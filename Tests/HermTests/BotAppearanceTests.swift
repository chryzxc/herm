import SwiftUI
import Testing

@testable import Herm

struct BotAppearanceTests {
    @MainActor @Test func preferencesSurviveReloadAndCanReturnToSharedAppearance() throws {
        let name = "bot-appearance-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = BotAppearanceStore(defaults: defaults)
        #expect(store.standard == .scout)
        #expect(BotAppearance.allCases.map(\.title) == ["Blink", "Wave", "Plush"])
        defaults.set("display", forKey: "herm.botEyeStyle")
        #expect(BotAppearanceStore(defaults: defaults).standard == .scout)
        store.standard = .herm
        store["sample"] = .puff
        let restored = BotAppearanceStore(defaults: defaults)
        #expect(restored.standard == .herm)
        #expect(restored["sample"] == .puff)
        #expect(restored["other"] == nil)
        restored["sample"] = nil
        #expect(BotAppearanceStore(defaults: defaults)["sample"] == nil)
    }

    @MainActor @Test(arguments: [#""herm""#, #"{"style":"classic"}"#])
    func oldClassicDefaultMovesToBlinkOnce(standard: String) throws {
        let name = "bot-appearance-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let json = #"{"standard":\#(standard),"overrides":{"first":"herm","second":"puff"}}"#
        defaults.set(Data(json.utf8), forKey: "herm.botAppearance")

        let store = BotAppearanceStore(defaults: defaults)
        #expect(store.standard == .scout)
        #expect(store["first"] == .herm)
        #expect(store["second"] == .puff)
        store.standard = .herm
        #expect(BotAppearanceStore(defaults: defaults).standard == .herm)
    }

    @Test func oldDisplayChoicesSelectTheFlatFace() throws {
        let decoder = JSONDecoder()
        for json in [#"{"style":"digital"}"#, #"{"style":"classic","eyes":"display"}"#] {
            let preset = try decoder.decode(BotAppearance.self, from: Data(json.utf8))
            #expect(preset == .scout)
        }
        let old = try decoder.decode(BotAppearance.self, from: Data(#"{"style":"classic"}"#.utf8))
        #expect(old == .herm)
    }

    @MainActor @Test func waveFollowsThePointerOnlyDuringItsGreeting() {
        let point = BotPointerTracking<EmptyView>.direction(CGPoint(x: 90, y: -4), size: 48)
        #expect(point == CGSize(width: 1, height: -1))
        let pointer = BotPointer(target: point, head: point, weight: 1)
        for preset in [BotAppearance.scout, .puff] {
            let turn = preset.gesture(mood: .idle, pose: .rest, pointer: pointer)
            #expect(turn.yaw > 0 && turn.pitch < 0 && !preset.spins)
        }
        let greeting = BotAppearance.herm.gesture(mood: .happy, pose: .rest, pointer: pointer)
        #expect(greeting.gaze.width > 0 && greeting.gaze.height < 0)
        #expect(greeting.yaw > 0 && greeting.yaw < 0.3)
        #expect(BotGesture.hover(for: .idle) == .wave)
        for mood in [BotMood.idle, .thinking, .approval, .tool] {
            let initial = BotAppearance.herm.gesture(mood: mood, pose: .rest)
            let hovered = BotAppearance.herm.gesture(mood: mood, pose: .rest, pointer: pointer)
            #expect(hovered.gaze == initial.gaze && hovered.yaw == initial.yaw)
        }
    }

    @Test func idleMotionPausesWithHost() {
        var frame = DockBotIndicatorFrame(date: Date(timeIntervalSinceReferenceDate: 10), moves: true)
        #expect(frame.face(id: "sample", busy: false).t == 0)
        #expect(frame.face(id: "sample", busy: false, idle: true).t > 0)
        frame = DockBotIndicatorFrame(date: frame.date, moves: false)
        #expect(frame.face(id: "sample", busy: false, idle: true).t == 0)
        let preferences = BotAppearance.scout
        #expect(preferences.gesture(mood: .idle, pose: .rest).yaw == 0)
        #expect(preferences.gesture(mood: .idle, pose: BotFacePose(t: 1)).yaw > 0)
        #expect(preferences.gesture(mood: .idle, pose: BotFacePose(t: 4)).yaw < 0)
    }

    @Test func pausedActivityAndIdlePausesFaceForward() {
        for mood in [BotMood.idle, .thinking, .tool, .handoff, .subagent, .clarify, .approval] {
            let pose = BotAppearance.scout.gesture(mood: mood, pose: .rest)
            #expect(pose.gaze == .zero && pose.yaw == 0 && pose.tilt == 0 && pose.pitch == 0)
        }
        for t in [2.6, 5.5, 8.5] {
            let pose = BotAppearance.scout.gesture(mood: .idle, pose: .at(t, busy: false))
            #expect(pose.gaze == .zero && pose.yaw == 0 && pose.tilt == 0 && pose.pitch == 0)
        }
    }

    @Test func pairedEyesBankTogetherAndStayInsideTheCrown() {
        var shapes = Set<HermFaceGenes.Body>()
        for index in 0..<100 {
            let genes = HermFaceGenes(id: "example-\(index)")
            let centered = BotScoutFace(genes: genes, yaw: 0)
            #expect(centered.centerY == 50 && centered.eyeAngle == 0)
            let left = BotScoutFace(genes: genes, yaw: -0.4)
            let right = BotScoutFace(genes: genes, yaw: 0.4)
            shapes.insert(left.shape)
            #expect(left.eyeAngle > 0 && right.eyeAngle < 0)
            for face in [left, right] {
                #expect(abs(face.eyeAngle) <= 32)
                if face.shape == .triangle || face.shape == .drop {
                    #expect(face.centerY > 50 && face.travel < 0.7)
                }
            }
        }
        #expect(shapes.isSuperset(of: [.orb, .triangle, .tile, .hex, .cloud]))
    }

    @Test func flatFacesHideAccessoriesWithoutChangingTheProfile() {
        var bot = BotSummary(
            id: "sample", name: "Sample", title: nil, description: nil, model: nil,
            isActive: true, chat: nil, avatarURL: nil, preview: nil, lastActive: nil,
            isHidden: false, hasAvatar: false, isDefault: false)
        #expect(BotAppearance.scout.accessory(for: bot) == .none)
        #expect(BotAppearance.herm.accessory(for: bot) == bot.liveFaceAccessory)
        bot.faceAccessory = .beanie
        #expect(BotAppearance.scout.accessory(for: bot) == .none)
        #expect(BotAppearance.herm.accessory(for: bot) == .beanie)
        bot.faceAccessoriesDisabled = true
        #expect(BotAppearance.scout.accessory(for: bot) == .none)
    }

    @Test func eyesLeadTheHeadAndReturnToRest() {
        func sample(_ t: Double) -> HermFaceGesture {
            BotAppearance.scout.gesture(mood: .idle, pose: BotFacePose(t: t))
        }
        #expect(sample(0.1).gaze.width > 0 && sample(0.1).yaw == 0)
        #expect(sample(1.1).yaw == sample(0.7).yaw)
        #expect(sample(1.1).gaze.height > sample(0.7).gaze.height)
        #expect(sample(1.9).gaze == .zero && sample(1.9).yaw > 0)
        #expect(sample(4).gaze.height > 0 && sample(4).yaw < 0)
        #expect(sample(7).pitch < 0 && sample(7).gaze.height < 0)
        #expect(sample(9.59).gaze == .zero && sample(9.59).yaw == 0)
    }

    @Test func musePupilsTrackDiagonallyInsideTheWhites() {
        #expect(BotAppearance.puff.eyes(for: HermFaceGenes(id: "sample")) == .pupil)
        #expect(BotMuseEyes.offset(for: .zero) == .zero)
        let offset = BotMuseEyes.offset(for: CGSize(width: -7, height: 6))
        #expect(offset.width < 0 && offset.height > 0)
        #expect(hypot(offset.width, offset.height) + 7 < 13)
    }

    @Test func flatFaceLooksRightWhileMuseFloatsLeft() {
        let early = BotFacePose(t: 0.5)
        let glance = BotAppearance.scout.gesture(mood: .idle, pose: early)
        let soft = BotAppearance.puff.gesture(mood: .idle, pose: early)
        #expect(glance.yaw > 0 && soft.yaw < 0)
        #expect(soft.bob < 0 && soft.gaze.width < 0)
        let nod = BotFacePose(t: 1.7)
        #expect(BotAppearance.puff.gesture(mood: .idle, pose: nod).pitch > 3)
        #expect(BotAppearance.scout.gesture(mood: .idle, pose: nod).pitch == 0)
        let hop = BotWorkingPose.reaction(at: 0.5, variation: 0)
        #expect(hop.adjusted(.gentle).lift < hop.adjusted(.subtle).lift)
        #expect(hop.adjusted(.gentle).scaleY == hop.scaleY)
    }
}
