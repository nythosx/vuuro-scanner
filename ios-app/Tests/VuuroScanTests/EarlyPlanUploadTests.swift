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

    private func room(grid: Int = 1) -> RoomPlanCaptureExport {
        var export = RoomPlanCaptureExport(story: 0, floors: [], walls: [], doors: [], windows: [], openings: [], objects: [])
        export.captureGroupId = "walk-1"
        export.headroomGrid = HeadroomGrid(cellM: 0.25, cells: [[1, 2, grid]])
        return export
    }

    func testTheSameRoomGetsTheSameFingerprint() {
        let location = CaptureLocation(lat: 52.37, lon: 4.89, accuracyM: 5, capturedAt: nil)
        let first = EarlyPlanUpload.fingerprint(room(), location: location)
        XCTAssertNotNil(first)
        XCTAssertEqual(first, EarlyPlanUpload.fingerprint(room(), location: location))
        XCTAssertNotEqual(first, EarlyPlanUpload.fingerprint(room(grid: 0), location: location))
        XCTAssertNotEqual(first, EarlyPlanUpload.fingerprint(room(), location: nil))
    }

    func testFinishReusesTheKeyOfARoomSentEarly() {
        let fingerprint = EarlyPlanUpload.fingerprint(room(), location: nil)
        let keys = [0: EarlyRoomKey(key: "key-room-1", fingerprint: fingerprint ?? "")]
        XCTAssertEqual(EarlyPlanUpload.reusedKey(keys, index: 0, fingerprint: fingerprint), "key-room-1")
        XCTAssertNil(EarlyPlanUpload.reusedKey(keys, index: 1, fingerprint: fingerprint))
        XCTAssertNil(EarlyPlanUpload.reusedKey(keys, index: 0, fingerprint: EarlyPlanUpload.fingerprint(room(grid: 0), location: nil)))
        XCTAssertNil(EarlyPlanUpload.reusedKey(keys, index: 0, fingerprint: nil))
    }

    func testTheCaptureBodyIsTheSameEachTimeItIsEncoded() throws {
        let client = ScanServiceClient()
        let first = try client.encodeCaptureBody(capture: room(), floor: "Ground")
        let second = try client.encodeCaptureBody(capture: room(), floor: "Ground")
        XCTAssertEqual(first, second)
    }

    func testTheStoredKeysSurviveASavedWalkthrough() throws {
        let keys = [2: EarlyRoomKey(key: "key-room-3", fingerprint: "abc")]
        let data = try JSONEncoder().encode(keys)
        XCTAssertEqual(try JSONDecoder().decode([Int: EarlyRoomKey].self, from: data), keys)
    }
}
