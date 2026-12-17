import XCTest
@testable import VuuroScan

final class PlanCacheKeepTests: XCTestCase {
    func testCaptureChunksLeaveThePlanImageAlone() {
        XCTAssertTrue(ScanServiceClient.leavesPlanAlone("lidar-capture/chunks"))
    }

    func testCaptureCompleteAndPlanChangesStillRefreshThePlanImage() {
        XCTAssertFalse(ScanServiceClient.leavesPlanAlone("lidar-capture/complete"))
        XCTAssertFalse(ScanServiceClient.leavesPlanAlone("capture"))
        XCTAssertFalse(ScanServiceClient.leavesPlanAlone("rooms"))
        XCTAssertFalse(ScanServiceClient.leavesPlanAlone(""))
    }
}
