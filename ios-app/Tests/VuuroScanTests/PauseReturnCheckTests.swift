import XCTest
@testable import VuuroScan

final class PauseReturnCheckTests: XCTestCase {
    private func run(_ check: inout PauseReturnCheck, light: Double?, seconds: Double, from start: Double = 0) -> PauseReturnCheck.Warning? {
        var last: PauseReturnCheck.Warning?
        var elapsed = start
        while elapsed < start + seconds {
            elapsed += 0.25
            last = check.add(light: light, step: 0.25, elapsed: elapsed)
        }
        return last
    }

    func testSameLightNearTheSpotHasNoWarning() {
        var check = PauseReturnCheck(pausedLight: 1000)
        XCTAssertNil(run(&check, light: 900, seconds: 10))
    }

    func testLightsOffWarnsDarkerAfterOneSecond() {
        var check = PauseReturnCheck(pausedLight: 1000)
        XCTAssertNil(run(&check, light: 300, seconds: 0.75))
        XCTAssertEqual(check.add(light: 300, step: 0.25, elapsed: 1), .darker)
    }

    func testMuchBrighterWarnsBrighter() {
        var check = PauseReturnCheck(pausedLight: 300)
        XCTAssertEqual(run(&check, light: 900, seconds: 2), .brighter)
    }

    func testOneDarkFrameDoesNotWarn() {
        var check = PauseReturnCheck(pausedLight: 1000)
        XCTAssertNil(check.add(light: 100, step: 0.25, elapsed: 0.25))
        XCTAssertNil(run(&check, light: 1000, seconds: 3, from: 0.25))
    }

    func testNotFoundAfterFifteenSecondsWarnsFarAway() {
        var check = PauseReturnCheck(pausedLight: 1000)
        XCTAssertNil(run(&check, light: 1000, seconds: 14.75))
        XCTAssertEqual(check.add(light: 1000, step: 0.25, elapsed: 15), .farAway)
    }

    func testLightChangeWinsOverFarAway() {
        var check = PauseReturnCheck(pausedLight: 1000)
        XCTAssertEqual(run(&check, light: 200, seconds: 20), .darker)
    }

    func testNoLightAtThePauseOnlyWarnsFarAway() {
        var check = PauseReturnCheck(pausedLight: nil)
        XCTAssertNil(run(&check, light: 50, seconds: 10))
        XCTAssertEqual(run(&check, light: 50, seconds: 6, from: 10), .farAway)
    }
}
