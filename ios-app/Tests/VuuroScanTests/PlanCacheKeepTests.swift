import XCTest
@testable import VuuroScan

final class PlanCacheKeepTests: XCTestCase {
    func testCaptureChunksLeaveThePlanImageAlone() {
        XCTAssertTrue(ScanServiceClient.leavesPlanAlone("lidar-capture/chunks"))
    }

    func testModelAndTestRenderUploadsLeaveThePlanImageAlone() {
        XCTAssertTrue(ScanServiceClient.leavesPlanAlone("lidar-model/chunks"))
        XCTAssertTrue(ScanServiceClient.leavesPlanAlone("lidar-model/complete"))
        XCTAssertTrue(ScanServiceClient.leavesPlanAlone("test-renders/render-1234/chunks"))
        XCTAssertTrue(ScanServiceClient.leavesPlanAlone("test-renders/render-1234/complete"))
        XCTAssertTrue(ScanServiceClient.leavesPlanAlone("client-events"))
        XCTAssertFalse(ScanServiceClient.leavesPlanAlone("photos-360"))
        XCTAssertFalse(ScanServiceClient.leavesPlanAlone("test-renders"))
    }

    func testCaptureCompleteAndPlanChangesStillRefreshThePlanImage() {
        XCTAssertFalse(ScanServiceClient.leavesPlanAlone("lidar-capture/complete"))
        XCTAssertFalse(ScanServiceClient.leavesPlanAlone("capture"))
        XCTAssertFalse(ScanServiceClient.leavesPlanAlone("rooms"))
        XCTAssertFalse(ScanServiceClient.leavesPlanAlone(""))
    }
}
