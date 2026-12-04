import XCTest
@testable import VuuroScan

final class PhotoTourSettingsTests: XCTestCase {
    func testPhotoStepIsOffWhenTurnedOff() {
        XCTAssertFalse(PhotoTourSettings.showsStep(photosAfterRoom: false, walkthrough: false))
    }

    func testPhotoStepOpensWhenTurnedOnOrForWalkThrough() {
        XCTAssertTrue(PhotoTourSettings.showsStep(photosAfterRoom: true, walkthrough: false))
        XCTAssertTrue(PhotoTourSettings.showsStep(photosAfterRoom: false, walkthrough: true))
    }

    func testDefaultIsOnWhenNothingIsStored() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "PhotoTourSettingsTests"))
        defaults.removePersistentDomain(forName: "PhotoTourSettingsTests")
        XCTAssertTrue(PhotoTourSettings.afterRoomDefault)
        XCTAssertTrue(PhotoTourSettings.afterRoom(defaults))
        XCTAssertTrue(PhotoTourSettings.showsStep(photosAfterRoom: PhotoTourSettings.afterRoom(defaults), walkthrough: false))
        defaults.set(false, forKey: PhotoTourSettings.afterRoomKey)
        XCTAssertFalse(PhotoTourSettings.afterRoom(defaults))
        defaults.removePersistentDomain(forName: "PhotoTourSettingsTests")
    }
}
