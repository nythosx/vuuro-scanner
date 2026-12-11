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
}
