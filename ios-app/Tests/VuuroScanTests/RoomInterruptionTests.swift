import XCTest
@testable import VuuroScan

final class RoomInterruptionTests: XCTestCase {
    private let roomError = NSError(domain: "RoomCaptureSession.CaptureError", code: 2)

    func testAnEndWhileAwayIsAnInterruptionAndTheRoomGoesOn() {
        XCTAssertTrue(RoomInterruption.isInterruption(error: roomError, away: true, secondsSinceReturn: nil))
    }

    func testAnEndRightAfterComingBackIsAnInterruption() {
        XCTAssertTrue(RoomInterruption.isInterruption(error: roomError, away: false, secondsSinceReturn: 1.5))
        XCTAssertFalse(RoomInterruption.isInterruption(error: roomError, away: false, secondsSinceReturn: 30))
    }

    func testAnErrorWhileInTheAppIsNotAnInterruption() {
        XCTAssertFalse(RoomInterruption.isInterruption(error: roomError, away: false, secondsSinceReturn: nil))
    }

    func testFinishingTheRoomIsNotAnInterruption() {
        XCTAssertFalse(RoomInterruption.isInterruption(error: nil, away: true, secondsSinceReturn: 1))
    }

    func testFloorAreaUsesTheOutlineAndFallsBackToTheSize() {
        let square = [SIMD2<Double>(0, 0), SIMD2<Double>(4, 0), SIMD2<Double>(4, 3), SIMD2<Double>(0, 3)]
        XCTAssertEqual(RoomInterruption.floorAreaM2(corners: square, width: 1, length: 1), 12, accuracy: 0.0001)
        XCTAssertEqual(RoomInterruption.floorAreaM2(corners: [], width: 4, length: 3), 12, accuracy: 0.0001)
        XCTAssertEqual(RoomInterruption.floorAreaM2(corners: [], width: -1, length: 3), 0, accuracy: 0.0001)
    }

    func testTheLargestPartIsKept() {
        XCTAssertEqual(RoomInterruption.bestIndex(areas: [8.2, 13.1, 12.9]), 1)
        XCTAssertEqual(RoomInterruption.bestIndex(areas: [0, 5]), 1)
        XCTAssertEqual(RoomInterruption.bestIndex(areas: [5, 5]), 0)
        XCTAssertNil(RoomInterruption.bestIndex(areas: [0, .nan]))
    }

    func testTheResumeTextSaysTheRoomGoesOn() {
        XCTAssertTrue(RoomInterruption.resumedText.contains("same room"))
        XCTAssertFalse(CaptureInterruptionText.screenshot.contains("can stop"))
    }

    func testTheRoomGoesOnAtMostTwiceAndNothingKeptHasAClearText() {
        XCTAssertEqual(RoomInterruption.maxResumes, 2)
        XCTAssertTrue(RoomInterruption.nothingKeptText.contains("Scan the room again"))
        XCTAssertFalse(RoomInterruption.nothingKeptText.localizedCaseInsensitiveContains("memory"))
    }
}
