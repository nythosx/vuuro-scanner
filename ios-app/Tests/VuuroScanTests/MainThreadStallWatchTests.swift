import XCTest
@testable import VuuroScan

final class MainThreadStallWatchTests: XCTestCase {
    func testAShortDelayIsNotLogged() {
        XCTAssertNil(StallReport.line(delayMS: 120, screen: "Scan report", heat: "fair"))
        XCTAssertNil(StallReport.line(delayMS: StallReport.thresholdMS - 1, screen: "Scan report", heat: "fair"))
    }

    func testAFreezeNamesTheScreenAndTheHeat() {
        XCTAssertEqual(
            StallReport.line(delayMS: 640, screen: "Scan report", heat: "fair"),
            "Screen froze for 640 ms on Scan report, heat fair"
        )
    }

    func testTheWatchCanBeStartedAndStoppedMoreThanOnce() {
        let watch = MainThreadStallWatch()
        watch.start()
        watch.start()
        watch.stop()
        watch.stop()
        watch.start()
        watch.stop()
    }

    func testTheMeshViewerGivesBackTheScreenItWasOpenedFrom() {
        XCTAssertEqual(MeshViewer.screenToRestore("Scan report"), "Scan report")
        XCTAssertEqual(MeshViewer.screenToRestore("Result"), "Result")
        XCTAssertNil(MeshViewer.screenToRestore("3D mesh, Photo"))
    }

    func testAReportToggleSaysWhatChangedAndHowManyAreWaiting() {
        var off = PendingObjectChange()
        off.excluded = true
        XCTAssertEqual(ScanReportLog.objectChange(off, waiting: 1), "Scan report: item turned off, 1 change waiting to save")
        var on = PendingObjectChange()
        on.excluded = false
        XCTAssertEqual(ScanReportLog.objectChange(on, waiting: 3), "Scan report: item turned on, 3 changes waiting to save")
        var removed = PendingObjectChange()
        removed.excluded = true
        removed.delete = true
        XCTAssertEqual(ScanReportLog.objectChange(removed, waiting: 2), "Scan report: item removed, 2 changes waiting to save")
        var renamed = PendingObjectChange()
        renamed.customName = "Desk"
        renamed.customNameChanged = true
        XCTAssertEqual(ScanReportLog.objectChange(renamed, waiting: 1), "Scan report: item renamed, 1 change waiting to save")
        XCTAssertEqual(ScanReportLog.objectChange(nil, waiting: 0), "Scan report: item change undone, 0 changes waiting to save")
    }
}
