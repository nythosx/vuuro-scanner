import XCTest
@testable import VuuroScan

final class CaptureExportFiniteTests: XCTestCase {
    private typealias Surface = RoomPlanCaptureExport.SurfaceExport

    private let good = Surface(identifier: "w1", category: "wall", confidence: "high", dimensions: [3, 2.4, 0], position: [0, 1, 0], yawDeg: 10, transform: Array(repeating: 1, count: 16))

    func testARoomWithANotANumberValueStillEncodesForUpload() throws {
        var badWall = good
        badWall.transform = [Double.nan] + Array(repeating: 1, count: 15)
        var badYaw = good
        badYaw.yawDeg = .infinity
        var badCorner = good
        badCorner.polygonCorners = [[0, 0, 0], [1, .nan, 0]]
        var export = RoomPlanCaptureExport(story: 0, floors: [good], walls: [good, badWall, badYaw], doors: [badCorner], windows: [], openings: [], objects: [])
        export.walkPathM = [[0, 0, 0], [Double.nan, 0, 0], [1, 0, 1]]
        export.headingDeg = .nan
        export.headroomShare = 0.5
        export.captureGroupId = "g1"
        export.headroomGrid = HeadroomGrid(cellM: .nan, cells: [])
        XCTAssertThrowsError(try JSONEncoder().encode(export))

        let cleaned = export.withFiniteValues()
        XCTAssertNoThrow(try JSONEncoder().encode(cleaned.export))
        XCTAssertEqual(cleaned.export.walls.count, 2)
        XCTAssertNil(cleaned.export.walls[1].yawDeg)
        XCTAssertTrue(cleaned.export.doors.isEmpty)
        XCTAssertEqual(cleaned.report.surfacesLeftOut, 2)
        XCTAssertEqual(cleaned.export.walkPathM?.count, 2)
        XCTAssertNil(cleaned.export.headingDeg)
        XCTAssertEqual(cleaned.export.headroomShare, 0.5)
        XCTAssertNil(cleaned.export.headroomGrid)
        XCTAssertEqual(cleaned.export.captureGroupId, "g1")
        XCTAssertNoThrow(try ScanServiceClient().encodeCaptureBody(capture: export, location: CaptureLocation(lat: .nan, lon: 4, accuracyM: 5, capturedAt: nil)))
        let badLocation = CaptureLocation(lat: .nan, lon: 4, accuracyM: 5, capturedAt: nil)
        let fingerprint = EarlyPlanUpload.fingerprint(export, location: badLocation)
        XCTAssertNotNil(fingerprint)
        XCTAssertEqual(fingerprint, EarlyPlanUpload.fingerprint(export, location: badLocation))
    }

    func testACleanRoomIsSentUnchanged() throws {
        var export = RoomPlanCaptureExport(story: 1, floors: [good], walls: [good], doors: [], windows: [], openings: [], objects: [])
        export.headroomGrid = HeadroomGrid(cellM: 0.5, cells: [[1]])
        let cleaned = export.withFiniteValues()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertTrue(cleaned.report.isClean)
        XCTAssertEqual(try encoder.encode(cleaned.export), try encoder.encode(export))
    }
}
