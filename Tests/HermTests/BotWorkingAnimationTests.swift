import Foundation
import Testing

@testable import Herm

struct BotWorkingAnimationTests {
    @Test func greetingPreservesLiveStates() {
        for mood in BotMood.allCases {
            let face = BotAvatarPresentation.face(for: mood, hovered: true, animated: true, hidden: false)
            #expect(face == (mood == .idle ? .happy : mood))
        }
        #expect(BotAvatarPresentation.face(for: .idle, hovered: true, animated: false, hidden: false) == .idle)
        #expect(BotAvatarPresentation.face(for: .idle, hovered: true, animated: true, hidden: true) == .idle)
        #expect(BotAvatarPresentation.face(for: .idle, hovered: false, animated: true, hidden: false) == .idle)
    }

    @Test func thinkingEyesLeadTheTiltAndHold() {
        func thinking(_ t: Double) -> HermFaceGesture {
            HermFaceGesture(mood: .thinking, pose: BotFacePose(t: t))
        }
        #expect(thinking(0.1).gaze.width < thinking(0).gaze.width)
        #expect(thinking(0.1).tilt == 0)
        #expect(thinking(0.5).tilt == -5)
        #expect(thinking(0.5).gaze == thinking(1.1).gaze)
        #expect(thinking(3.6).gaze == thinking(0).gaze)
        #expect(HermFaceGesture(mood: .idle, pose: .rest).gaze == .zero)
    }

    @Test func eyesLeadTheHeadAcrossBothSides() {
        func scan(_ t: Double) -> HermFaceGesture {
            HermFaceGesture(mood: .tool, pose: BotFacePose(t: t))
        }
        #expect(scan(0.12).gaze.width > 0 && scan(0.12).yaw == 0)
        #expect(scan(0.6).yaw > 0.3)
        #expect(scan(1.8).yaw < -0.3)
        #expect(abs(scan(2.4).yaw - scan(0).yaw) < 0.0001)
        for mood in BotMood.allCases {
            let still = HermFaceGesture(mood: mood, pose: .rest)
            #expect(still.yaw == 0 && still.pitch == 0)
        }
    }

    @Test func peekHoldsAndSkipHasASmallerSecondHop() {
        let peek = BotWorkingPose.reaction(at: 0.5, variation: 4)
        #expect(peek.reach > 0.1 && peek.rotation < -9)
        let first = BotWorkingPose.reaction(at: 0.33, variation: 5)
        let second = BotWorkingPose.reaction(at: 0.67, variation: 5)
        #expect(first.lift > second.lift && second.lift > 0.3)
        #expect(BotWorkingPose.reaction(at: 0.5, variation: 5).lift < 0.001)
    }

    @Test func doubleNodStaysCentered() {
        for time in [0.33, 0.67] {
            let pose = BotWorkingPose.reaction(at: time, variation: 3)
            #expect(pose.reach == 0 && pose.rotation > 2 && pose.scaleY < 1)
        }
        #expect(abs(BotWorkingPose.reaction(at: 0.5, variation: 3).rotation) < 0.0001)
    }

    @Test func reactionsStartAndFinishAtRest() {
        for variation in 0..<BotWorkingPose.reactionCount {
            for time in [-1.0, 0, 1.2, 10] {
                let pose = BotWorkingPose.reaction(at: time, variation: variation)
                #expect(abs(pose.lift) < 0.0001)
                #expect(abs(pose.reach) < 0.0001)
                #expect(abs(pose.rotation) < 0.0001)
                #expect(abs(pose.scaleX - 1) < 0.0001)
                #expect(abs(pose.scaleY - 1) < 0.0001)
            }
        }
    }

    @Test func adjacentUpdatesHaveDistinctBoundedGestures() {
        let poses = (0..<BotWorkingPose.reactionCount).map { BotWorkingPose.reaction(at: 0.5, variation: $0) }
        #expect(poses[0].reach < 0)
        #expect(abs(poses[1].reach) < 0.0001)
        #expect(poses[2].reach > 0)
        for variation in 0..<BotWorkingPose.reactionCount {
            for tick in 0...120 {
                let pose = BotWorkingPose.reaction(at: Double(tick) / 100, variation: variation)
                #expect(pose.lift >= 0 && pose.lift <= 1)
                #expect(abs(pose.reach) <= 0.3)
                #expect(abs(pose.rotation) <= 25)
                #expect((0.98...1.02).contains(pose.scaleX))
                #expect((0.98...1.02).contains(pose.scaleY))
            }
        }
    }

    @Test func hopsAnticipateAndLandBeforeSettling() {
        let crouch = BotWorkingPose.reaction(at: 0.08, variation: 0)
        #expect(crouch.lift == 0)
        #expect(crouch.scaleX > 1 && crouch.scaleY < 1)
        #expect(abs(BotWorkingPose.reaction(at: 0.5, variation: 0).lift - 1) < 0.0001)
        let landing = BotWorkingPose.reaction(at: 1.02, variation: 0)
        #expect(landing.lift < 0.0001)
        #expect(landing.scaleX > 1 && landing.scaleY < 1)
    }

    @Test func rapidUpdatesContinueFromTheVisiblePose() {
        var current = BotWorkingPose.at(0.5)
        for update in 0..<20 {
            let start = BotWorkingPose.reaction(at: 0, variation: update % BotWorkingPose.reactionCount, from: current)
            #expect(start.lift == current.lift)
            #expect(start.reach == current.reach)
            #expect(start.rotation == current.rotation)
            #expect(start.scaleX == current.scaleX && start.scaleY == current.scaleY)
            let nextFrame = BotWorkingPose.reaction(
                at: 0.001, variation: update % BotWorkingPose.reactionCount, from: current)
            #expect(abs(nextFrame.lift - current.lift) < 0.001)
            #expect(abs(nextFrame.rotation - current.rotation) < 0.01)
            current = BotWorkingPose.reaction(at: 0.3, variation: update % BotWorkingPose.reactionCount, from: current)
        }
        let settled = BotWorkingPose.reaction(at: BotWorkingPose.reactionDuration, variation: 0, from: current)
        #expect(settled.lift == 0 && settled.reach == 0 && settled.rotation == 0)
        #expect(settled.scaleX == 1 && settled.scaleY == 1)
    }

    @Test func waitingHopFollowsTilesFromLeftToRight() {
        let left = BotWorkingPose.at(0.3)
        let right = BotWorkingPose.at(0.9)
        #expect(left.reach < 0 && right.reach > 0)
        #expect(left.rotation < 0 && right.rotation > 0)
        #expect(abs(left.lift - right.lift) < 0.0001)
        #expect(BotWorkingPose.stridePhase(at: 1.5) == 1)
        #expect(BotWorkingPose.stridePhase(at: 2.8) == 0)
    }

    @Test func waitingMotionSettlesAndRepeats() {
        for tick in 0..<280 {
            let time = Double(tick) / 100
            let pose = BotWorkingPose.at(time)
            let repeated = BotWorkingPose.at(time + 280)
            #expect(pose.lift >= 0 && pose.lift <= 0.4)
            #expect(abs(pose.lift - repeated.lift) < 0.0001)
        }
        #expect(abs(BotWorkingPose.at(1.5).lift) < 0.0001)
        #expect(BotWorkingPose.at(-1).lift == 0)
    }
}
