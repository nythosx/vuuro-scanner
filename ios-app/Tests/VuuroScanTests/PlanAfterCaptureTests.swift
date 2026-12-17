import XCTest
@testable import VuuroScan

final class PlanAfterCaptureTests: XCTestCase {
    func testMacksSeventeenDecemberWallFitCountsAsAChange() {
        XCTAssertTrue(PlanAfterCapture.changed(before: 10.83, after: 10.74))
    }

    func testTheSameAreaIsNoChange() {
        XCTAssertFalse(PlanAfterCapture.changed(before: 10.74, after: 10.742))
    }

    func testNoAreaBeforeIsNoChange() {
        XCTAssertFalse(PlanAfterCapture.changed(before: nil, after: 10.74))
    }

    func testANoteForAnotherScanIsIgnored() {
        let note = Notification(name: .scanPlanRefitted, object: nil, userInfo: [PlanAfterCapture.sessionIdKey: "other-scan"])
        XCTAssertNil(PlanAfterCapture.plan(in: note, sessionId: "this-scan"))
    }
}
