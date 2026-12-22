import XCTest
import simd
@testable import VuuroScan

final class LidarPauseReasonTests: XCTestCase {
    func testStandingStillDoesNotWarnButBlockedSavingDoes() {
        XCTAssertFalse(LidarRecordingStatus.warnsWhenStuck(.notMoved))
        XCTAssertFalse(LidarRecordingStatus.warnsWhenStuck(.waiting))
        XCTAssertTrue(LidarRecordingStatus.warnsWhenStuck(.writerBusy))
        XCTAssertTrue(LidarRecordingStatus.warnsWhenStuck(.noDepth))
        XCTAssertTrue(LidarRecordingStatus.warnsWhenStuck(.lowStorage))
    }

    func testHeatNoteOnlyWhenSeriousOrCritical() {
        XCTAssertNil(LidarRecordingStatus.heatNote(.nominal))
        XCTAssertNil(LidarRecordingStatus.heatNote(.fair))
        XCTAssertNotNil(LidarRecordingStatus.heatNote(.serious))
        XCTAssertNotNil(LidarRecordingStatus.heatNote(.critical))
        XCTAssertNotEqual(LidarRecordingStatus.heatNote(.serious), LidarRecordingStatus.heatNote(.critical))
    }
}

final class LidarStairsHintTests: XCTestCase {
    func testTheStairsTipShowsOnceWhenStairsAreFirstFoundAndHidesAfterItsTime() {
        var hint = LidarStairsHint()
        XCTAssertFalse(hint.update(stairsFound: false, at: 0))
        XCTAssertTrue(hint.update(stairsFound: true, at: 5))
        XCTAssertTrue(hint.update(stairsFound: false, at: 5 + LidarStairsHint.showSeconds - 0.1))
        XCTAssertFalse(hint.update(stairsFound: false, at: 5 + LidarStairsHint.showSeconds))
        XCTAssertFalse(hint.update(stairsFound: true, at: 40))
    }

    func testANewRoomCanShowTheStairsTipAgain() {
        var hint = LidarStairsHint()
        XCTAssertTrue(hint.update(stairsFound: true, at: 1))
        XCTAssertFalse(hint.update(stairsFound: true, at: 30))
        hint.reset()
        XCTAssertTrue(hint.update(stairsFound: true, at: 31))
    }
}

final class LidarTrackingStatusTests: XCTestCase {
    func testOneFrameThatJumpsToTheOriginIsDropped() {
        var filter = LidarPoseJumpFilter()
        XCTAssertTrue(filter.accepts(SIMD3(-2.43, -0.68, 0.41), at: 285.43))
        XCTAssertFalse(filter.accepts(SIMD3(0.01, -0.07, -0.18), at: 285.53))
        XCTAssertTrue(filter.accepts(SIMD3(-2.41, -0.63, 0.46), at: 285.67))
    }

    func testNormalWalkingIsKept() {
        var filter = LidarPoseJumpFilter()
        for step in 0..<50 {
            XCTAssertTrue(filter.accepts(SIMD3(Float(step) * 0.15, 0, 0), at: Double(step) * 0.1))
        }
    }

    func testANewPositionThatHoldsIsAcceptedAfterAFewFrames() {
        var filter = LidarPoseJumpFilter()
        XCTAssertTrue(filter.accepts(SIMD3(0, 0, 0), at: 0))
        var accepted = false
        for index in 1...LidarPoseJumpFilter.acceptAfterJumps {
            accepted = filter.accepts(SIMD3(5, 0, 0), at: Double(index) * 0.01)
        }
        XCTAssertTrue(accepted)
        XCTAssertTrue(filter.accepts(SIMD3(5.05, 0, 0), at: 0.1))
    }

    func testWarningShowsOnlyAfterTwoSecondsWithoutTracking() {
        var watch = LidarPauseWatch()
        XCTAssertNil(watch.update(.trackingInsufficientFeatures, at: 10))
        XCTAssertNil(watch.update(.trackingInsufficientFeatures, at: 11.9))
        XCTAssertEqual(watch.update(.trackingInsufficientFeatures, at: 12), .trackingInsufficientFeatures)
        XCTAssertNil(watch.update(nil, at: 12.1))
        XCTAssertNil(watch.update(.trackingExcessiveMotion, at: 13))
    }

    func testEveryReasonHasAMessage() {
        for reason in LidarSkipReason.allCases {
            XCTAssertFalse(LidarRecordingStatus.message(reason).isEmpty)
        }
    }

    func testAppNotInFrontSaysRecordingPausedNotKeepSteady() {
        let message = LidarRecordingStatus.message(.appInactive)
        XCTAssertTrue(message.hasPrefix("Recording paused"))
        XCTAssertFalse(message.contains("steady"))
    }

    private func frame(_ index: Int) -> MeshFrame {
        MeshFrame(index: index, cameraTransform: matrix_identity_float4x4, verticalFieldOfView: 60, imageURL: nil, imageWidth: 1920, imageHeight: 1440, fx: 1337, fy: 1337, cx: 960, cy: 720, depthURL: nil, confidenceURL: nil, depthWidth: 0, depthHeight: 0)
    }

    func testFramesBeforeTheLastResetInTheSameRoomAreDropped() {
        let frames = (1...10).map(frame)
        let resets = [
            LidarPoseReset(room: 1, atS: 20, roomFirstKeyframe: 1, firstKeyframeAfter: 4),
            LidarPoseReset(room: 1, atS: 50, roomFirstKeyframe: 1, firstKeyframeAfter: 7)
        ]
        let result = LidarPoseReset.usable(frames, resets: resets)
        XCTAssertEqual(result.frames.map(\.index), [7, 8, 9, 10])
        XCTAssertEqual(result.dropped, 6)
    }

    func testWithoutResetsTheFramesAfterAJumpAreLeftOutWhenMostCameBefore() {
        var frames = (1...8).map(frame)
        frames[5].linearMPerS = 9.7
        let result = LidarPoseReset.usable(frames, resets: [])
        XCTAssertEqual(result.frames.map(\.index), [1, 2, 3, 4, 5])
        XCTAssertEqual(result.dropped, 3)
    }

    func testWithoutResetsTheFramesBeforeAFastTurnAreLeftOutWhenMostCameAfter() {
        var frames = (1...7).map(frame)
        frames[2].motionDegPerS = 400
        let result = LidarPoseReset.usable(frames, resets: [])
        XCTAssertEqual(result.frames.map(\.index), [3, 4, 5, 6, 7])
        XCTAssertEqual(result.dropped, 2)
    }

    func testWithoutResetsASmallPositionFixIsNotAJump() {
        var frames = (1...6).map(frame)
        frames[2].linearMPerS = 4
        let result = LidarPoseReset.usable(frames, resets: [])
        XCTAssertEqual(result.dropped, 0)
    }

    func testWithoutResetsASteadyCaptureKeepsEveryFrame() {
        var frames = (1...6).map(frame)
        frames[3].linearMPerS = 1.0
        frames[3].motionDegPerS = 99
        let result = LidarPoseReset.usable(frames, resets: [])
        XCTAssertEqual(result.frames.map(\.index), [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(result.dropped, 0)
    }

    func testAResetInOneRoomKeepsTheOtherRoomsFrames() {
        let frames = (1...8).map(frame)
        let resets = [LidarPoseReset(room: 2, atS: 90, roomFirstKeyframe: 5, firstKeyframeAfter: 7)]
        let result = LidarPoseReset.usable(frames, resets: resets)
        XCTAssertEqual(result.frames.map(\.index), [1, 2, 3, 4, 7, 8])
        XCTAssertEqual(result.dropped, 2)
    }

    private func timedFrame(_ index: Int, at time: Double) -> MeshFrame {
        var result = frame(index)
        result.timestamp = time
        return result
    }

    func testDepthOnlyFramesBeforeAResetAreDroppedByTheirOwnIndex() {
        let depthFrames = (1...10).map { timedFrame($0, at: Double($0)) }
        let resets = [LidarPoseReset(room: 1, atS: 20, roomFirstKeyframe: 1, firstKeyframeAfter: 4, roomFirstDepthFrame: 2, firstDepthFrameAfter: 6)]
        let result = LidarPoseReset.usableDepthFrames(depthFrames, resets: resets, keyframes: [])
        XCTAssertEqual(result.frames.map(\.index), [1, 6, 7, 8, 9, 10])
        XCTAssertEqual(result.dropped, 4)
    }

    func testOlderCapturesDropDepthOnlyFramesByKeyframeTime() {
        let keyframes = [timedFrame(1, at: 10), timedFrame(2, at: 12), timedFrame(3, at: 20), timedFrame(4, at: 25)]
        let depthFrames = [timedFrame(1, at: 9), timedFrame(2, at: 11), timedFrame(3, at: 19.9), timedFrame(4, at: 20), timedFrame(5, at: 30)]
        let resets = [LidarPoseReset(room: 1, atS: 20, roomFirstKeyframe: 1, firstKeyframeAfter: 3)]
        let result = LidarPoseReset.usableDepthFrames(depthFrames, resets: resets, keyframes: keyframes)
        XCTAssertEqual(result.frames.map(\.index), [1, 4, 5])
        XCTAssertEqual(result.dropped, 2)
    }

    func testDepthOnlyFramesStayWhenTheResetTimeIsUnknown() {
        let depthFrames = [timedFrame(1, at: 5), frame(2)]
        let resets = [LidarPoseReset(room: 1, atS: 20, roomFirstKeyframe: 1, firstKeyframeAfter: 3)]
        let result = LidarPoseReset.usableDepthFrames(depthFrames, resets: resets, keyframes: [frame(1), frame(3)])
        XCTAssertEqual(result.dropped, 0)
    }

    func testWithoutResetsDepthOnlyFramesAfterAJumpAreLeftOutByTime() {
        var keyframes = (1...6).map { timedFrame($0, at: Double($0 * 10)) }
        keyframes[4].linearMPerS = 9.7
        let depthFrames = [timedFrame(1, at: 5), timedFrame(2, at: 35), timedFrame(3, at: 49.9), timedFrame(4, at: 50), timedFrame(5, at: 65), frame(6)]
        let result = LidarPoseReset.usableDepthFrames(depthFrames, resets: [], keyframes: keyframes)
        XCTAssertEqual(result.frames.map(\.index), [1, 2, 3, 6])
        XCTAssertEqual(result.dropped, 2)
    }

    func testWithoutResetsDepthOnlyFramesBeforeAJumpAreLeftOutWhenMostCameAfter() {
        var keyframes = (1...6).map { timedFrame($0, at: Double($0 * 10)) }
        keyframes[1].linearMPerS = 9.7
        let depthFrames = [timedFrame(1, at: 5), timedFrame(2, at: 19.9), timedFrame(3, at: 20), timedFrame(4, at: 90)]
        let result = LidarPoseReset.usableDepthFrames(depthFrames, resets: [], keyframes: keyframes)
        XCTAssertEqual(result.frames.map(\.index), [3, 4])
        XCTAssertEqual(result.dropped, 2)
    }

    func testNoResetsKeepsEveryFrame() {
        let frames = (1...3).map(frame)
        let result = LidarPoseReset.usable(frames, resets: [])
        XCTAssertEqual(result.frames.count, 3)
        XCTAssertEqual(result.dropped, 0)
    }

    func testResetEventsRoundTripWithSnakeCaseKeys() throws {
        var stats = LidarCaptureStats()
        stats.poseResets = 1
        stats.poseResetEvents = [LidarPoseReset(room: 1, atS: 31.5, roomFirstKeyframe: 1, firstKeyframeAfter: 126)]
        let data = try JSONEncoder().encode(stats)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"pose_reset_events\""))
        XCTAssertEqual(try JSONDecoder().decode(LidarCaptureStats.self, from: data), stats)
    }

    private func pose(x: Float, yawDeg: Float) -> simd_float4x4 {
        let r = yawDeg * .pi / 180
        var m = matrix_identity_float4x4
        m.columns.0 = SIMD4<Float>(cos(r), 0, -sin(r), 0)
        m.columns.2 = SIMD4<Float>(sin(r), 0, cos(r), 0)
        m.columns.3 = SIMD4<Float>(x, 0, 0, 1)
        return m
    }

    func testSlowHandIsSteadyAndFastTurnIsNot() {
        var motion = LidarMotionSpeed()
        motion.update(pose(x: 0, yawDeg: 0), at: 10)
        motion.update(pose(x: 0.02, yawDeg: 2), at: 10.1)
        XCTAssertTrue(motion.steady)
        motion.update(pose(x: 0.02, yawDeg: 12), at: 10.2)
        XCTAssertGreaterThan(motion.angularDegPerS, 90)
        XCTAssertFalse(motion.steady)
    }

    func testFastWalkIsNotSteady() {
        var motion = LidarMotionSpeed()
        motion.update(pose(x: 0, yawDeg: 0), at: 5)
        motion.update(pose(x: 0.2, yawDeg: 0), at: 5.1)
        XCTAssertEqual(motion.linearMPerS, 2, accuracy: 0.01)
        XCTAssertFalse(motion.steady)
    }

    func testBlurryFrameIsHeldOnlyForALimitedTime() {
        XCTAssertTrue(LidarMotionSpeed.holdsKeyframe(steady: false, secondsSinceLastKeyframe: 0.5))
        XCTAssertFalse(LidarMotionSpeed.holdsKeyframe(steady: false, secondsSinceLastKeyframe: 3.1))
        XCTAssertFalse(LidarMotionSpeed.holdsKeyframe(steady: true, secondsSinceLastKeyframe: 0.5))
        XCTAssertFalse(LidarMotionSpeed.holdsKeyframe(steady: false, secondsSinceLastKeyframe: .infinity))
    }

    func testSteadyFrameIsStillHeldWhenItsBlurIsHigh() {
        XCTAssertTrue(LidarMotionSpeed.holdsKeyframe(steady: true, blurPx: 9, secondsSinceLastKeyframe: 0.5))
        XCTAssertFalse(LidarMotionSpeed.holdsKeyframe(steady: true, blurPx: 2, secondsSinceLastKeyframe: 0.5))
        XCTAssertFalse(LidarMotionSpeed.holdsKeyframe(steady: true, blurPx: 9, secondsSinceLastKeyframe: 3.1))
        XCTAssertFalse(LidarMotionSpeed.holdsKeyframe(steady: false, blurPx: 9, secondsSinceLastKeyframe: 0.5, movedFar: true))
    }

    func testAPhotoBlurAboveFourPixelsIsHeld() {
        XCTAssertTrue(LidarMotionSpeed.holdsKeyframe(steady: true, blurPx: 4.5, secondsSinceLastKeyframe: 0.5))
        XCTAssertFalse(LidarMotionSpeed.holdsKeyframe(steady: true, blurPx: 3.5, secondsSinceLastKeyframe: 0.5))
        XCTAssertTrue(LidarMotionSpeed.holdsKeyframe(steady: true, blurPx: 9, secondsSinceLastKeyframe: 2.9))
    }

    func testThePaceGaugeFillsUpToTheSixPixelLimitAndIsSmoothed() {
        XCTAssertEqual(LidarMotionSpeed.paceRatio(blurPx: 0), 0)
        XCTAssertEqual(LidarMotionSpeed.paceRatio(blurPx: 3), 0.5, accuracy: 0.001)
        XCTAssertEqual(LidarMotionSpeed.paceRatio(blurPx: 6), 1, accuracy: 0.001)
        XCTAssertEqual(LidarMotionSpeed.paceRatio(blurPx: 60), 1.5, accuracy: 0.001)
        XCTAssertEqual(LidarMotionSpeed.paceRatio(blurPx: .nan), 0)
        XCTAssertEqual(LidarMotionSpeed.smoothedPace(previous: 0, blurPx: 10), 4, accuracy: 0.001)
        XCTAssertEqual(LidarMotionSpeed.smoothedPace(previous: 10, blurPx: -5), 6, accuracy: 0.001)
    }

    func testThePaceCueNeedsSixPixelsToShowAndFallsBelowFourToHide() {
        XCTAssertFalse(LidarMotionSpeed.paceTooFast(blurPx: 5, showing: false))
        XCTAssertTrue(LidarMotionSpeed.paceTooFast(blurPx: 7, showing: false))
        XCTAssertTrue(LidarMotionSpeed.paceTooFast(blurPx: 5, showing: true))
        XCTAssertFalse(LidarMotionSpeed.paceTooFast(blurPx: 3.5, showing: true))
    }

    func testMacksSixteenDecemberWalkingPaceShowsThePaceCue() {
        XCTAssertTrue(LidarMotionSpeed.paceTooFast(blurPx: 2, walkMPerS: 0.13, showing: false))
        XCTAssertFalse(LidarMotionSpeed.paceTooFast(blurPx: 2, walkMPerS: 0.06, showing: false))
        XCTAssertFalse(LidarMotionSpeed.paceTooFast(blurPx: 2, walkMPerS: 0.1, showing: false))
        XCTAssertTrue(LidarMotionSpeed.paceTooFast(blurPx: 2, walkMPerS: 0.1, showing: true))
        XCTAssertFalse(LidarMotionSpeed.paceTooFast(blurPx: 2, walkMPerS: 0.07, showing: true))
    }

    func testWalkingSpeedIsSmoothedAndIgnoresBadValues() {
        XCTAssertEqual(LidarMotionSpeed.smoothedWalk(previous: 0, mPerS: 1), 0.15, accuracy: 0.001)
        XCTAssertEqual(LidarMotionSpeed.smoothedWalk(previous: 0.1, mPerS: .nan), 0.1, accuracy: 0.001)
        XCTAssertEqual(LidarMotionSpeed.smoothedWalk(previous: 0, mPerS: 100), LidarMotionSpeed.steadyLinearMPerS * 4 * LidarMotionSpeed.walkSmoothing, accuracy: 0.001)
        var walk: Float = 0
        for _ in 0..<30 { walk = LidarMotionSpeed.smoothedWalk(previous: walk, mPerS: 0.13) }
        XCTAssertTrue(LidarMotionSpeed.paceTooFast(blurPx: 0, walkMPerS: walk, showing: false))
    }

    func testAHoldThatEndsWithTheMoveAwayAndABlurryPhotoWarns() {
        XCTAssertTrue(LidarMotionSpeed.warnsAfterHold(holdEnd: "moved_far", blurPx: 7))
        XCTAssertFalse(LidarMotionSpeed.warnsAfterHold(holdEnd: "moved_far", blurPx: 5))
        XCTAssertFalse(LidarMotionSpeed.warnsAfterHold(holdEnd: "steady", blurPx: 9))
        XCTAssertFalse(LidarMotionSpeed.warnsAfterHold(holdEnd: "timed_out", blurPx: 9))
        XCTAssertFalse(LidarMotionSpeed.warnsAfterHold(holdEnd: nil, blurPx: 9))
    }

    func testWarnsOnlyWhenMoreThanHalfTheFramesAreLeftOut() {
        XCTAssertTrue(LidarPoseReset.mostlyLeftOut(dropped: 190, total: 200))
        XCTAssertTrue(LidarPoseReset.mostlyLeftOut(dropped: 101, total: 200))
        XCTAssertFalse(LidarPoseReset.mostlyLeftOut(dropped: 100, total: 200))
        XCTAssertFalse(LidarPoseReset.mostlyLeftOut(dropped: 0, total: 0))
    }

    func testConfigAfterKeepsReadingUntilTheMeshShowsOrTheLimitPasses() {
        let early = LidarSessionConfigReport(sceneDepth: true, smoothedSceneDepth: true, sceneReconstruction: "other")
        let later = LidarSessionConfigReport(sceneDepth: true, smoothedSceneDepth: true, sceneReconstruction: "mesh_with_classification")
        XCTAssertFalse(LidarSessionConfigReport.settled(early, secondsSinceFirstRead: 0))
        XCTAssertFalse(LidarSessionConfigReport.settled(early, secondsSinceFirstRead: 9.9))
        XCTAssertTrue(LidarSessionConfigReport.settled(early, secondsSinceFirstRead: 10))
        XCTAssertTrue(LidarSessionConfigReport.settled(later, secondsSinceFirstRead: 0))
        XCTAssertTrue(LidarSessionConfigReport.settled(LidarSessionConfigReport(sceneDepth: true, smoothedSceneDepth: true, sceneReconstruction: "mesh"), secondsSinceFirstRead: 0))
        XCTAssertFalse(LidarSessionConfigReport.settled(LidarSessionConfigReport(sceneDepth: true, smoothedSceneDepth: true, sceneReconstruction: "none"), secondsSinceFirstRead: 1))
    }
}

final class LidarKeyframeBlurTests: XCTestCase {
    func testAWaitKeepsTheSharpestFrameItSawAndUsesItOnlyWhenSharperThanNow() {
        XCTAssertTrue(LidarMotionSpeed.keepsHeldCandidate(bestBlurPx: nil, blurPx: 12))
        XCTAssertTrue(LidarMotionSpeed.keepsHeldCandidate(bestBlurPx: 12, blurPx: 5))
        XCTAssertFalse(LidarMotionSpeed.keepsHeldCandidate(bestBlurPx: 5, blurPx: 12))
        XCTAssertTrue(LidarMotionSpeed.usesHeldCandidate(bestBlurPx: 5, blurPx: 13))
        XCTAssertFalse(LidarMotionSpeed.usesHeldCandidate(bestBlurPx: 5, blurPx: 2))
        XCTAssertFalse(LidarMotionSpeed.usesHeldCandidate(bestBlurPx: nil, blurPx: 13))
    }

    func testTheLogSaysWhyAWaitForASteadierMomentEnded() {
        XCTAssertEqual(LidarMotionSpeed.holdEnd(releasing: true, movedFar: true, waitedS: 5), "room_end")
        XCTAssertEqual(LidarMotionSpeed.holdEnd(releasing: false, movedFar: true, waitedS: 5), "moved_far")
        XCTAssertEqual(LidarMotionSpeed.holdEnd(releasing: false, movedFar: false, waitedS: LidarMotionSpeed.steadyWaitLimitS), "timed_out")
        XCTAssertEqual(LidarMotionSpeed.holdEnd(releasing: false, movedFar: false, waitedS: 1), "steady")
    }

    func testTheHoldStillNoteShowsAfterASecondOfWaiting() {
        XCTAssertFalse(LidarMotionSpeed.showsHoldNote(heldForS: 0))
        XCTAssertFalse(LidarMotionSpeed.showsHoldNote(heldForS: 0.6))
        XCTAssertTrue(LidarMotionSpeed.showsHoldNote(heldForS: 1))
        XCTAssertFalse(LidarMotionSpeed.showsHoldNote(heldForS: .nan))
        XCTAssertFalse(LidarMotionSpeed.showsHoldNote(heldForS: 2, sinceHiddenS: 1))
        XCTAssertTrue(LidarMotionSpeed.showsHoldNote(heldForS: 2, sinceHiddenS: LidarMotionSpeed.holdNoteRestS))
    }

    func testBlurGrowsWithTurnSpeedAndExposure() {
        let slow = LidarMotionSpeed.blurPixels(angularDegPerS: 10, linearMPerS: 0, exposureS: 1.0 / 60, focalPx: 1400, distanceM: 2)
        let fast = LidarMotionSpeed.blurPixels(angularDegPerS: 40, linearMPerS: 0, exposureS: 1.0 / 60, focalPx: 1400, distanceM: 2)
        let longer = LidarMotionSpeed.blurPixels(angularDegPerS: 40, linearMPerS: 0, exposureS: 1.0 / 30, focalPx: 1400, distanceM: 2)
        XCTAssertEqual(fast, 40 * .pi / 180 * 1400 / 60, accuracy: 0.01)
        XCTAssertLessThan(slow, fast)
        XCTAssertEqual(longer, fast * 2, accuracy: 0.01)
    }

    func testSlidingCloseBlursMoreThanSlidingFar() {
        let near = LidarMotionSpeed.blurPixels(angularDegPerS: 0, linearMPerS: 0.5, exposureS: 1.0 / 60, focalPx: 1400, distanceM: 1)
        let far = LidarMotionSpeed.blurPixels(angularDegPerS: 0, linearMPerS: 0.5, exposureS: 1.0 / 60, focalPx: 1400, distanceM: 4)
        XCTAssertEqual(near, far * 4, accuracy: 0.01)
    }

    func testNoExposureGivesNoBlur() {
        XCTAssertEqual(LidarMotionSpeed.blurPixels(angularDegPerS: 90, linearMPerS: 1, exposureS: 0, focalPx: 1400, distanceM: 2), 0)
        XCTAssertEqual(LidarMotionSpeed.blurPixels(angularDegPerS: 90, linearMPerS: 1, exposureS: .nan, focalPx: 1400, distanceM: 2), 0)
    }

    func testCenterDepthReadsTheMiddlePixel() {
        var millimeters = [UInt16](repeating: 0, count: 16)
        millimeters[2 * 4 + 2] = 1850
        let data = millimeters.withUnsafeBufferPointer { Data(buffer: $0) }
        let depth = LidarDepthCopy(width: 4, height: 4, millimeters: data, confidence: nil)
        XCTAssertEqual(LidarMotionSpeed.centerDepthM(depth) ?? 0, 1.85, accuracy: 1e-4)
        XCTAssertNil(LidarMotionSpeed.centerDepthM(LidarDepthCopy(width: 4, height: 4, millimeters: Data(count: 32), confidence: nil)))
        XCTAssertNil(LidarMotionSpeed.centerDepthM(LidarDepthCopy(width: 4, height: 4, millimeters: Data(count: 4), confidence: nil)))
    }

    func testTheTurnSlowerCueShowsWhenMostRecentPhotosAreBlurry() {
        XCTAssertFalse(LidarMotionSpeed.slowDownCue(recentBlurPx: [13, 14, 12], showing: false))
        XCTAssertTrue(LidarMotionSpeed.slowDownCue(recentBlurPx: [13, 14, 2, 12, 9, 1], showing: false))
        XCTAssertFalse(LidarMotionSpeed.slowDownCue(recentBlurPx: [13, 2, 2, 12, 9, 1], showing: false))
        XCTAssertTrue(LidarMotionSpeed.slowDownCue(recentBlurPx: [13, 2, 2, 12, 2, 1], showing: true))
        XCTAssertFalse(LidarMotionSpeed.slowDownCue(recentBlurPx: [2, 2, 2, 12, 2, 1], showing: true))
        XCTAssertEqual(LidarRecordingStatus.slowDownText, "Turn slower for sharp photos.")
    }

    func testTheTurnSlowerCueGoesAwayWhenThePhoneIsStill() {
        XCTAssertTrue(LidarMotionSpeed.clearsSlowDownCue(steady: true, secondsSinceLastKeyframe: 3.5))
        XCTAssertFalse(LidarMotionSpeed.clearsSlowDownCue(steady: true, secondsSinceLastKeyframe: 1))
        XCTAssertFalse(LidarMotionSpeed.clearsSlowDownCue(steady: false, secondsSinceLastKeyframe: 10))
    }

    func testMedianIgnoresNotANumber() {
        XCTAssertEqual(LidarMotionSpeed.median([5, .nan, 1, 3]), 3)
        XCTAssertEqual(LidarMotionSpeed.median([]), 0)
    }
}

final class LidarHighResPlanTests: XCTestCase {
    func testAHighResPhotoIsTakenOnlyWhenSteadyFarEnoughCoolAndUnderTheLimit() {
        func reason(taken: Int = 0, failures: Int = 0, inFlight: Bool = false, hot: Bool = false, lowStorage: Bool = false, sharp: Bool = true, since: TimeInterval = 5, moved: Bool = true) -> String? {
            LidarHighResPlan.skipReason(taken: taken, failures: failures, inFlight: inFlight, hot: hot, lowStorage: lowStorage, sharp: sharp, secondsSinceLast: since, movedEnough: moved)
        }
        XCTAssertNil(reason())
        XCTAssertEqual(reason(failures: LidarHighResPlan.failuresToStop), "stopped_after_failures")
        XCTAssertEqual(reason(taken: LidarHighResPlan.maxPerRoom), "room_limit")
        XCTAssertEqual(reason(hot: true), "hot")
        XCTAssertEqual(reason(lowStorage: true), "low_storage")
        XCTAssertEqual(reason(inFlight: true), "busy")
        XCTAssertEqual(reason(sharp: false), "moving")
        XCTAssertEqual(reason(since: 0.5), "too_close")
        XCTAssertEqual(reason(moved: false), "too_close")
        XCTAssertEqual(LidarHighResPlan.skipReason(taken: 0, failures: 0, inFlight: false, hot: false, lowStorage: false, sharp: true, secondsSinceLast: 5, movedEnough: true, captureBytes: LidarHighResPlan.maxBytesPerCapture), "capture_size_limit")
        XCTAssertTrue(LidarHighResPlan.counted("hot"))
        XCTAssertFalse(LidarHighResPlan.counted("moving"))
        XCTAssertFalse(LidarHighResPlan.counted("too_close"))
    }

    func testAHighResPhotoWithADifferentViewOrOddCentreIsLeftOut() {
        XCTAssertNil(LidarHighResPlan.mismatch(highResFx: 2793, highResCx: 2016, highResCy: 1512, highResWidth: 4032, highResHeight: 3024, videoFx: 1330, videoWidth: 1920))
        XCTAssertEqual(LidarHighResPlan.mismatch(highResFx: 3300, highResCx: 2016, highResCy: 1512, highResWidth: 4032, highResHeight: 3024, videoFx: 1330, videoWidth: 1920), "fov_differs")
        XCTAssertEqual(LidarHighResPlan.mismatch(highResFx: 1330, highResCx: 968, highResCy: 728, highResWidth: 4032, highResHeight: 3024, videoFx: 1330, videoWidth: 1920), "intrinsics_off_centre")
        XCTAssertEqual(LidarHighResPlan.mismatch(highResFx: 0, highResCx: 2016, highResCy: 1512, highResWidth: 4032, highResHeight: 3024, videoFx: 1330, videoWidth: 1920), "intrinsics_missing")
    }

    func testBlurIsComparedAsIfEveryPhotoWere1920Wide() {
        XCTAssertEqual(LidarHighResPlan.referenceBlurPx(12, imageWidth: 3840) ?? 0, 6, accuracy: 1e-5)
        XCTAssertEqual(LidarHighResPlan.referenceBlurPx(5, imageWidth: 1920) ?? 0, 5, accuracy: 1e-5)
        XCTAssertNil(LidarHighResPlan.referenceBlurPx(nil, imageWidth: 1920))
        XCTAssertNil(LidarHighResPlan.referenceBlurPx(.nan, imageWidth: 1920))
        XCTAssertEqual(LidarHighResPlan.referenceBlurPx(5, imageWidth: 0) ?? 0, 5, accuracy: 1e-5)
    }
}

final class LidarHeatPlanTests: XCTestCase {
    @MainActor
    func testANewScanIsRefusedOnlyWhenThePhoneIsCritical() {
        XCTAssertFalse(LidarHeatPlan.refusesNewScan(.nominal))
        XCTAssertFalse(LidarHeatPlan.refusesNewScan(.fair))
        XCTAssertFalse(LidarHeatPlan.refusesNewScan(.serious))
        XCTAssertTrue(LidarHeatPlan.refusesNewScan(.critical))
    }

    func testOnlySeriousOrCriticalHeatEasesTheWork() {
        XCTAssertFalse(LidarHeatPlan.isHot(.nominal))
        XCTAssertFalse(LidarHeatPlan.isHot(.fair))
        XCTAssertTrue(LidarHeatPlan.isHot(.serious))
        XCTAssertTrue(LidarHeatPlan.isHot(.critical))
        XCTAssertFalse(LidarHeatPlan.isWarm(.nominal))
        XCTAssertTrue(LidarHeatPlan.isWarm(.fair))
        XCTAssertEqual(LidarHeatPlan.depthOnlyIntervalS(eased: false), LidarHeatPlan.normalDepthOnlyIntervalS)
        XCTAssertEqual(LidarHeatPlan.depthOnlyIntervalS(eased: true), LidarHeatPlan.hotDepthOnlyIntervalS)
        XCTAssertGreaterThan(LidarHeatPlan.meshIntervalS(eased: true), LidarHeatPlan.meshIntervalS(eased: false))
        XCTAssertGreaterThan(LidarHeatPlan.keyframeIntervalS(warm: true), LidarHeatPlan.keyframeIntervalS(warm: false))
        XCTAssertGreaterThan(LidarHeatPlan.coverageIntervalS(warm: true), LidarHeatPlan.coverageIntervalS(warm: false))
        XCTAssertEqual(LidarHeatPlan.keyframeIntervalS(warm: false), 0.25)
        XCTAssertFalse(LidarHeatPlan.endsRoom(.serious))
        XCTAssertTrue(LidarHeatPlan.endsRoom(.critical))
    }

    func testAHotPhoneSlowsTheCoverageMapAndTheLiveMesh() {
        XCTAssertGreaterThan(LidarHeatPlan.coverageIntervalS(warm: true, hot: true), LidarHeatPlan.coverageIntervalS(warm: true))
        XCTAssertEqual(LidarHeatPlan.liveMeshFps(.nominal), 30)
        XCTAssertEqual(LidarHeatPlan.liveMeshFps(.fair), 15)
        XCTAssertEqual(LidarHeatPlan.liveMeshFps(.serious), 10)
        XCTAssertEqual(LidarHeatPlan.liveMeshFps(.critical), 10)
        XCTAssertLessThan(LidarHeatPlan.liveMeshRebuildS(.nominal), LidarHeatPlan.liveMeshRebuildS(.fair))
        XCTAssertLessThan(LidarHeatPlan.liveMeshRebuildS(.fair), LidarHeatPlan.liveMeshRebuildS(.serious))
    }

    func testTheWorkMeterAddsThreadTimeAndLeavesTheNestedMeshCopyOutOfTheTotal() {
        let meter = LidarWorkMeter()
        let start = LidarWorkMeter.threadSeconds()
        var sum = 0.0
        for index in 0..<200_000 { sum += Double(index).squareRoot() }
        XCTAssertGreaterThan(sum, 0)
        meter.add(.photos, since: start)
        XCTAssertGreaterThan(meter.read()[.photos] ?? 0, 0)
        meter.reset()
        XCTAssertTrue(meter.read().isEmpty)
        let summary = LidarWorkMeter.summary([.mainLoop: 10, .meshCopy: 4, .photos: 5], cpuSeconds: 60)
        XCTAssertTrue(summary.hasPrefix("our work 15.0 s (25%) of the app's 60 s CPU"))
        XCTAssertTrue(summary.contains("mesh copy 4.0 s"))
        XCTAssertTrue(LidarWorkMeter.summary([:], cpuSeconds: nil).contains("of the app's not known CPU"))
        XCTAssertEqual(LidarWorkMeter.keyed([.meshSave: 1.26]), ["mesh_save": 1.3])
    }

    func testCpuPercentIsCpuTimeOverWallTime() {
        XCTAssertEqual(LidarHeatPlan.cpuPercent(cpuSeconds: 2.5, wallSeconds: 1) ?? 0, 250, accuracy: 1e-9)
        XCTAssertNil(LidarHeatPlan.cpuPercent(cpuSeconds: 1, wallSeconds: 0))
        XCTAssertNil(LidarHeatPlan.cpuPercent(cpuSeconds: -1, wallSeconds: 1))
        XCTAssertNil(LidarHeatPlan.cpuPercent(cpuSeconds: .nan, wallSeconds: 1))
    }

    func testHeatNamesAndEventKeys() throws {
        XCTAssertEqual(LidarHeatPlan.name(2), "serious")
        XCTAssertEqual(LidarHeatPlan.name(9), "unknown")
        let event = LidarThermalEvent(atS: 120, state: 2, cpuPercent: 180, batteryPercent: 64, charging: true, lowPowerMode: false, keyframes: 90, depthOnlyFrames: 400, highResFrames: 12, eased: true)
        let data = try JSONEncoder().encode(event)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"cpu_percent\""))
        XCTAssertTrue(text.contains("\"battery_percent\""))
        XCTAssertEqual(try JSONDecoder().decode(LidarThermalEvent.self, from: data), event)
    }
}
