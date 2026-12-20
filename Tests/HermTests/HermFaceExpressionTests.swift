import Foundation
import Testing

@testable import Herm

struct HermFaceExpressionTests {
    private func gesture(_ mood: BotMood, at time: Double) -> HermFaceGesture {
        HermFaceGesture(mood: mood, pose: BotFacePose(t: time))
    }

    @Test func approvalChecksTheBadgeWhileClarificationTiltsToTheOtherSide() {
        let early = gesture(.approval, at: 0.12)
        #expect(early.gaze.width > 0 && early.gaze.height < 0 && early.yaw == 0)
        let check = gesture(.approval, at: 0.65)
        #expect(check.yaw > 0 && check.pitch < 0 && check.bob < 0)
        #expect(gesture(.approval, at: 2).gaze == gesture(.approval, at: 0).gaze)

        let question = gesture(.clarify, at: 0.65)
        #expect(question.gaze.width < 0 && question.yaw < 0)
        #expect(question.tilt < 0 && gesture(.clarify, at: 2).tilt > 0)
    }

    @Test func replyingNodsTwiceThenPauses() {
        let first = gesture(.replying, at: 0.275)
        let second = gesture(.replying, at: 0.825)
        #expect(first.pitch > second.pitch && second.pitch > 2)
        #expect(first.gaze.height > second.gaze.height && second.gaze.height > 0)
        #expect(abs(gesture(.replying, at: 0.55).pitch) < 0.001)
        #expect(abs(gesture(.replying, at: 1.6).pitch) < 0.001)
    }

    @Test func compressionReboundsAfterTheSqueeze() {
        let pressed = gesture(.compressing, at: 0.4)
        let released = gesture(.compressing, at: 1.3)
        #expect(pressed.squeeze == 1 && pressed.pitch > 0 && pressed.bob == 0)
        #expect(released.squeeze == 0 && released.pitch == 0 && released.bob < 0)
        #expect(gesture(.compressing, at: 2).squeeze == 0)
    }

    @Test func everyPresetFollowsTheHandoffArcAtItsOwnPace() {
        for preset in BotAppearance.allCases {
            let still = preset.gesture(mood: .handoff, pose: .rest)
            #expect(still.handoffProgress == 0.5 && still.gaze.height == 0)
            var sawPeak = false
            for tick in 1...60 {
                let pose = BotFacePose(t: Double(tick) / 15)
                let pass = preset.gesture(mood: .handoff, pose: pose)
                #expect((0...1).contains(pass.handoffProgress))
                #expect(abs(pass.gaze.height + 6 * pass.handoffLift) < 0.001)
                if pass.handoffLift > 0.99 && pass.yaw > 0 { sawPeak = true }
            }
            #expect(sawPeak)
        }
    }
}
