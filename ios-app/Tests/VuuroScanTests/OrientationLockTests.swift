import XCTest
@testable import VuuroScan

@MainActor
final class OrientationLockTests: XCTestCase {
    func testClosingTheTourPhotoStepKeepsTheScanScreenInPortrait() {
        let before = OrientationLock.portraitHolds
        OrientationLock.holdPortrait()
        OrientationLock.holdPortrait()
        OrientationLock.releasePortrait()
        XCTAssertEqual(OrientationLock.mask, .portrait)
        OrientationLock.releasePortrait()
        XCTAssertEqual(OrientationLock.portraitHolds, before)
        if before == 0 {
            XCTAssertEqual(OrientationLock.mask, .allButUpsideDown)
        }
    }
}
