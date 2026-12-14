import XCTest
@testable import VuuroScan

@MainActor
final class LidarScanSideGaugesTests: XCTestCase {
    func testThePanRingIsGreenAtAGoodSpeedAndRedWhenTooFast() {
        XCTAssertEqual(LidarPaceGauge.tint(ratio: 0.3, fast: false), .good)
        XCTAssertEqual(LidarPaceGauge.tint(ratio: 0.8, fast: false), .nearLimit)
        XCTAssertEqual(LidarPaceGauge.tint(ratio: 0.3, fast: true), .tooFast)
    }

    func testThePanRingAlwaysShowsALittleAndNeverOverfills() {
        XCTAssertEqual(LidarPaceGauge.fill(0), 0.04, accuracy: 0.0001)
        XCTAssertEqual(LidarPaceGauge.fill(2), 1, accuracy: 0.0001)
    }

    func testTheHeatButtonSaysTheNoteOrThatTheTemperatureIsFine() {
        XCTAssertEqual(LidarHeatButton.text("Hot"), "Hot")
        XCTAssertEqual(LidarHeatButton.text(nil), LidarRecordingStatus.heatOkText)
    }

    func testThePanRingSaysSlowDownWhenTooFast() {
        XCTAssertEqual(LidarPaceGauge.caption(fast: true), "Slow down")
        XCTAssertEqual(LidarPaceGauge.caption(fast: false), "Pan speed")
    }
}
