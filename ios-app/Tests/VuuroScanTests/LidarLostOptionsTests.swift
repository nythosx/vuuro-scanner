import XCTest
@testable import VuuroScan

final class LidarLostOptionsTests: XCTestCase {
    func testNothingIsLostWhenEverySupportedOptionIsOn() {
        XCTAssertEqual(LidarCaptureRecorder.lostOptions(depthSupported: true, hasDepth: true, smoothedSupported: true, hasSmoothed: true, meshSupported: true, hasMesh: true), [])
    }

    func testAMeshThatRoomPlanDroppedIsNamed() {
        XCTAssertEqual(LidarCaptureRecorder.lostOptions(depthSupported: true, hasDepth: true, smoothedSupported: true, hasSmoothed: true, meshSupported: true, hasMesh: false), ["mesh"])
    }

    func testDroppedDepthAndMeshAreNamedTogether() {
        XCTAssertEqual(LidarCaptureRecorder.lostOptions(depthSupported: true, hasDepth: false, smoothedSupported: true, hasSmoothed: false, meshSupported: true, hasMesh: false), ["depth", "smoothed depth", "mesh"])
    }

    func testTheMeshIsNudgedOnceWhenItIsOnButNothingCameAfterTwentySeconds() {
        XCTAssertTrue(LidarCaptureRecorder.meshKickDue(meshOn: true, roomMeshPieces: 0, secondsInRoom: 20, alreadyKicked: false))
        XCTAssertFalse(LidarCaptureRecorder.meshKickDue(meshOn: true, roomMeshPieces: 0, secondsInRoom: 19, alreadyKicked: false))
        XCTAssertFalse(LidarCaptureRecorder.meshKickDue(meshOn: true, roomMeshPieces: 0, secondsInRoom: 60, alreadyKicked: true))
        XCTAssertFalse(LidarCaptureRecorder.meshKickDue(meshOn: true, roomMeshPieces: 3, secondsInRoom: 60, alreadyKicked: false))
        XCTAssertFalse(LidarCaptureRecorder.meshKickDue(meshOn: false, roomMeshPieces: 0, secondsInRoom: 60, alreadyKicked: false))
    }

    func testTheNoLiveMeshNoteShowsFifteenSecondsAfterTheNudgeWhenStillNothingCame() {
        XCTAssertTrue(LidarCaptureRecorder.meshUnavailableDue(kicked: true, secondsSinceKick: 15, roomMeshPieces: 0, alreadyShown: false))
        XCTAssertFalse(LidarCaptureRecorder.meshUnavailableDue(kicked: true, secondsSinceKick: 14, roomMeshPieces: 0, alreadyShown: false))
        XCTAssertFalse(LidarCaptureRecorder.meshUnavailableDue(kicked: false, secondsSinceKick: 60, roomMeshPieces: 0, alreadyShown: false))
        XCTAssertFalse(LidarCaptureRecorder.meshUnavailableDue(kicked: true, secondsSinceKick: 60, roomMeshPieces: 2, alreadyShown: false))
        XCTAssertFalse(LidarCaptureRecorder.meshUnavailableDue(kicked: true, secondsSinceKick: 60, roomMeshPieces: 0, alreadyShown: true))
    }

    @MainActor
    func testTheNoLiveMeshNoteIsClearedForTheNextRoom() {
        let status = LidarRecordingStatus()
        status.setMeshUnavailable(true)
        XCTAssertTrue(status.meshUnavailable)
        status.clear()
        XCTAssertFalse(status.meshUnavailable)
    }

    func testAPhoneWithoutLiDARHasNothingToAddBack() {
        XCTAssertEqual(LidarCaptureRecorder.lostOptions(depthSupported: false, hasDepth: false, smoothedSupported: false, hasSmoothed: false, meshSupported: false, hasMesh: false), [])
    }
}
