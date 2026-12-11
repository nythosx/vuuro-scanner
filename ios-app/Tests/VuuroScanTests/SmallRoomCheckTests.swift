import XCTest
@testable import VuuroScan

final class SmallRoomCheckTests: XCTestCase {
    func testMacksRoomOfOneSquareMetreAfterFifteenSecondsIsSmall() {
        let check = SmallRoomCheck.check(areaM2: 1.1, seconds: 15)
        XCTAssertNotNil(check)
        XCTAssertEqual(check?.logLine(), "1.1 m² after 15 s")
        XCTAssertTrue(check?.message { $0 }.hasPrefix("This room is only 1.1 m² after 15 s") ?? false)
    }

    func testANormalRoomIsNotSmall() {
        XCTAssertNil(SmallRoomCheck.check(areaM2: 17.3, seconds: 320))
    }

    func testATinyRoomScannedSlowlyIsStillAsked() {
        XCTAssertNotNil(SmallRoomCheck.check(areaM2: 1.5, seconds: 90))
    }

    func testABigRoomFinishedInAFewSecondsIsAsked() {
        XCTAssertNotNil(SmallRoomCheck.check(areaM2: 12, seconds: 8))
    }

    func testWithoutAStartTimeNothingIsAsked() {
        XCTAssertNil(SmallRoomCheck.check(areaM2: 1, seconds: nil))
        XCTAssertNil(SmallRoomCheck.check(areaM2: .nan, seconds: 10))
    }
}
