import AVFoundation
import XCTest
@testable import VuuroScan

final class ExposureCapTests: XCTestCase {
    func testTheCapIsAHundredAndTwentiethOfASecondInsideTheCameraRange() {
        let low = CMTime(value: 1, timescale: 8000)
        let high = CMTime(value: 1, timescale: 3)
        XCTAssertEqual(ExposureCap.cappedDuration(minimum: low, maximum: high).seconds, 1.0 / 120.0, accuracy: 0.00001)
    }

    func testTheCapStaysInsideWhatTheCameraAllows() {
        let tooShort = CMTime(value: 1, timescale: 60)
        let tooLong = CMTime(value: 1, timescale: 240)
        XCTAssertEqual(ExposureCap.cappedDuration(minimum: tooShort, maximum: CMTime(value: 1, timescale: 3)).seconds, 1.0 / 60.0, accuracy: 0.00001)
        XCTAssertEqual(ExposureCap.cappedDuration(minimum: CMTime(value: 1, timescale: 8000), maximum: tooLong).seconds, 1.0 / 240.0, accuracy: 0.00001)
    }

    func testTheCapIsSetAgainWhenTheCameraDriftsBackToALongerExposure() {
        let drifted = 1.0 / 60.0
        let held = 1.0 / 120.0
        XCTAssertTrue(ExposureCap.needsReapply(exposureS: drifted, applied: true, now: 10, lastAt: -.infinity, count: 0))
        XCTAssertFalse(ExposureCap.needsReapply(exposureS: held, applied: true, now: 10, lastAt: -.infinity, count: 0))
        XCTAssertFalse(ExposureCap.needsReapply(exposureS: drifted, applied: false, now: 10, lastAt: -.infinity, count: 0))
        XCTAssertFalse(ExposureCap.needsReapply(exposureS: drifted, applied: true, now: 10, lastAt: 9, count: 1))
        XCTAssertTrue(ExposureCap.needsReapply(exposureS: drifted, applied: true, now: 12, lastAt: 9, count: 1))
        XCTAssertFalse(ExposureCap.needsReapply(exposureS: drifted, applied: true, now: 100, lastAt: 9, count: ExposureCap.maxReapplies))
    }

    func testTheShorterExposureIsOffUntilTheUserTurnsItOn() {
        let key = "shortExposureEnabled"
        let before = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertFalse(ExposureCapSettings.isEnabled)
        ExposureCapSettings.isEnabled = true
        XCTAssertTrue(ExposureCapSettings.isEnabled)
    }

    func testTwelveMegapixelPhotosAreOffUntilTheUserTurnsThemOn() throws {
        let name = "ExposureCapTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertFalse(HighResPhotoSettings.isEnabled(defaults))
        defaults.set(true, forKey: HighResPhotoSettings.key)
        XCTAssertTrue(HighResPhotoSettings.isEnabled(defaults))
    }
}
