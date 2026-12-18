import XCTest
@testable import VuuroScan

final class UploadShownAreaTests: XCTestCase {
    private func export(floorIds: [String]) -> RoomPlanCaptureExport {
        let floors = floorIds.map { id -> RoomPlanCaptureExport.SurfaceExport in
            var floor = RoomPlanCaptureExport.SurfaceExport(identifier: id, category: "floor", confidence: "high")
            floor.polygonCorners = [[0, 0, 0], [3, 0, 0], [3, 0, 4], [0, 0, 4]]
            return floor
        }
        return RoomPlanCaptureExport(story: 0, floors: floors, walls: [], doors: [], windows: [], openings: [], objects: [])
    }

    private func rooms(_ specs: [(id: String, area: Double)]) throws -> [FloorPlan.Room] {
        let items = specs.map { spec -> String in
            """
            {
              "room_id": "\(spec.id)", "label": "\(spec.id)", "floor_area_m2": \(spec.area), "perimeter_m": 14,
              "bounding_dimensions_m": {"width_m": 3.0, "length_m": 4.0},
              "confidence": "high", "outline_m": [[0,0],[3,0],[3,4],[0,4]],
              "coverage": {"score": 90, "confidence_counts": {"high": 1, "medium": 0, "low": 0}, "usable": true, "message": null},
              "openings": [], "objects": [], "structure_origin_m": null, "room_type": null, "floor": null
            }
            """
        }
        return try JSONDecoder().decode([FloorPlan.Room].self, from: Data(("[" + items.joined(separator: ",") + "]").utf8))
    }

    func testTheUploadRowShowsTheAreaTheServerKeptForThatRoom() throws {
        let plan = try rooms([("room-01-FLOOR-A", 10.66), ("room-02-FLOOR-B", 7.5)])
        XCTAssertEqual(UploadProgressCoordinator.shownAreaM2(for: export(floorIds: ["FLOOR-A"]), in: plan), 10.66, accuracy: 0.0001)
        XCTAssertEqual(UploadProgressCoordinator.shownAreaM2(for: export(floorIds: ["FLOOR-B"]), in: plan), 7.5, accuracy: 0.0001)
    }

    func testARoomWithTwoFloorsAddsBothServerAreas() throws {
        let plan = try rooms([("room-01-FLOOR-A", 6), ("room-02-FLOOR-B", 4)])
        XCTAssertEqual(UploadProgressCoordinator.shownAreaM2(for: export(floorIds: ["FLOOR-A", "FLOOR-B"]), in: plan), 10, accuracy: 0.0001)
    }

    func testTheAppAreaIsRoundedLikeTheServerSoBothScreensShowTheSameTenths() {
        var floor = RoomPlanCaptureExport.SurfaceExport(identifier: "FLOOR-A", category: "floor", confidence: "high")
        floor.polygonCorners = [[0, 0, 0], [2.5, 0, 0], [2.5, 0, 4.2196], [0, 0, 4.2196]]
        let export = RoomPlanCaptureExport(story: 0, floors: [floor], walls: [], doors: [], windows: [], openings: [], objects: [])
        XCTAssertEqual(export.floorAreaM2, 10.55, accuracy: 0.000001)
        XCTAssertEqual(String(format: "%.1f", export.floorAreaM2), String(format: "%.1f", 10.55))
    }

    func testWithoutAMatchingServerRoomTheAppAreaIsShown() throws {
        let plan = try rooms([("room-rescan-1a2b3c4d", 9)])
        XCTAssertEqual(UploadProgressCoordinator.shownAreaM2(for: export(floorIds: ["FLOOR-A"]), in: plan), 12, accuracy: 0.0001)
        XCTAssertEqual(UploadProgressCoordinator.shownAreaM2(for: export(floorIds: ["FLOOR-A"]), in: nil), 12, accuracy: 0.0001)
    }
}
