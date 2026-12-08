import XCTest
@testable import VuuroScan

final class EarlyPlanUploadTests: XCTestCase {
    func testAServerAnswerOfNoFloorPlanYetIsRecognised() {
        let body = "{\"error\":{\"code\":\"no_floor_plan_yet\",\"message\":\"No rooms yet.\"}}"
        XCTAssertTrue(EarlyPlanUpload.isNoFloorPlanYet(ScanServiceError.unexpectedStatus(409, body: body)))
        XCTAssertTrue(EarlyPlanUpload.isNoFloorPlanYet(ScanServiceError.noFloorPlanYet))
    }

    func testOtherErrorsAreNotTakenForNoFloorPlanYet() {
        XCTAssertFalse(EarlyPlanUpload.isNoFloorPlanYet(ScanServiceError.unexpectedStatus(409, body: "{\"error\":{\"code\":\"room_id_conflict\"}}")))
        XCTAssertFalse(EarlyPlanUpload.isNoFloorPlanYet(ScanServiceError.unexpectedStatus(500, body: "no_floor_plan_yet")))
        XCTAssertFalse(EarlyPlanUpload.isNoFloorPlanYet(ScanServiceError.transport(URLError(.notConnectedToInternet))))
        XCTAssertFalse(EarlyPlanUpload.isNoFloorPlanYet(PlainError(message: "no_floor_plan_yet")))
    }
}
