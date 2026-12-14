import XCTest
@testable import VuuroScan

final class ScanGapPromptTests: XCTestCase {
    func testTheTitleGivesTheFloorShareWhenTheFloorHasHoles() {
        let report = ScanGapReport(gaps: [ScanGapReport.Gap(kind: .floor, amount: 3.75), ScanGapReport.Gap(kind: .wallTop, amount: 5.7)], floorPercent: 48.6)
        XCTAssertEqual(report.title { $0 }, "Only 48% of the floor is scanned")
        let text = report.message { $0 }
        XCTAssertTrue(text.contains("Floor: 3.8 m² still missing, 48% scanned"))
        XCTAssertTrue(text.contains("Tops of walls: 5.7 m not scanned yet"))
        XCTAssertTrue(report.hasHoles)
    }

    func testWithoutFloorHolesTheTitleStaysGeneral() {
        let report = ScanGapReport(gaps: [ScanGapReport.Gap(kind: .corner, amount: 2)], floorPercent: 99)
        XCTAssertEqual(report.title { $0 }, "Some parts are missing")
        XCTAssertFalse(report.hasHoles)
    }

    func testTheLogLineNamesEveryGap() {
        let report = ScanGapReport(gaps: [ScanGapReport.Gap(kind: .floor, amount: 3.75)], floorPercent: 48.6)
        XCTAssertEqual(report.logLine(), "floor 49%, floor 3.8")
    }

    func testTheWarningGivesTheMeasuredFloorShareNotTheSteadiedOneOnScreen() {
        var snapshot = ScanCoverageSnapshot()
        snapshot.missing = [CoverageCell(x: 0, z: 0), CoverageCell(x: 1, z: 0), CoverageCell(x: 2, z: 0), CoverageCell(x: 3, z: 0)]
        snapshot.floorPercent = ScanCoverageGrid.steady(91.5, shown: 96)
        snapshot.measuredFloorPercent = 91.5
        let report = ScanGapReport(snapshot, roomIsDark: false)
        XCTAssertEqual(snapshot.floorPercent ?? 0, 96, accuracy: 0.001)
        XCTAssertEqual(report.title { $0 }, "Only 91% of the floor is scanned")
        XCTAssertTrue(report.logLine().hasPrefix("floor 92%"))
    }

    @MainActor
    func testTheNextPromptWaitsUntilTheAlertHasReallyClosed() async {
        var checks = 0
        let free = await GapPromptTiming.waitUntilFree(isBusy: {
            checks += 1
            return checks < 5
        }, minimum: 10_000_000, maximum: 2_000_000_000, poll: 10_000_000)
        XCTAssertTrue(free)
        XCTAssertEqual(checks, 5)
    }

    @MainActor
    func testTheNextPromptStillGoesOnWhenTheAlertNeverCloses() async {
        let free = await GapPromptTiming.waitUntilFree(isBusy: { true }, minimum: 10_000_000, maximum: 100_000_000, poll: 10_000_000)
        XCTAssertFalse(free)
    }

    @MainActor
    func testTheNextPromptWaitsAtLeastTheShortPause() async {
        var checks = 0
        let free = await GapPromptTiming.waitUntilFree(isBusy: {
            checks += 1
            return false
        }, minimum: 50_000_000, maximum: 1_000_000_000, poll: 10_000_000)
        XCTAssertTrue(free)
        XCTAssertEqual(checks, 1)
    }
}
