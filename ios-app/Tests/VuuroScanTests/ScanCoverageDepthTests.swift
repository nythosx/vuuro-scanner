import XCTest
import simd
@testable import VuuroScan

final class ScanCoverageDepthTests: XCTestCase {
    private let camera = SIMD3<Float>(0, 1.5, 0)

    private func grid(columns: Int, rows: Int, _ point: (Int, Int) -> SIMD3<Float>?) -> [ScanCoverageDepthPoint?] {
        var result: [ScanCoverageDepthPoint?] = []
        for row in 0..<rows {
            for column in 0..<columns {
                guard let world = point(column, row) else {
                    result.append(nil)
                    continue
                }
                result.append(ScanCoverageDepthPoint(world: world, depth: simd_distance(world, camera)))
            }
        }
        return result
    }

    func testFloorBelowTheCameraIsFloor() {
        let points = grid(columns: 4, rows: 3) { column, row in SIMD3<Float>(Float(column) * 0.1, 0, -1 - Float(row) * 0.1) }
        let faces = ScanCoverageDepth.faces(points: points, columns: 4, rows: 3, camera: camera)
        XCTAssertEqual(faces.count, 12)
        XCTAssertTrue(faces.allSatisfy { $0.classification == ScanCoverageGrid.floorClass })
        XCTAssertTrue(faces.allSatisfy { $0.normalY > 0.99 })
        let cells = ScanCoverageGrid.cells(from: faces)
        XCTAssertFalse(cells.floor.isEmpty)
        XCTAssertTrue(cells.wall.isEmpty)
    }

    func testUprightSurfaceIsWall() {
        let points = grid(columns: 4, rows: 3) { column, row in SIMD3<Float>(Float(column) * 0.1, 1.5 - Float(row) * 0.1, -2) }
        let faces = ScanCoverageDepth.faces(points: points, columns: 4, rows: 3, camera: camera)
        XCTAssertEqual(faces.count, 12)
        XCTAssertTrue(faces.allSatisfy { $0.classification == ScanCoverageGrid.wallClass })
        XCTAssertFalse(ScanCoverageGrid.cells(from: faces).wall.isEmpty)
    }

    func testCeilingAboveTheCameraIsCeiling() {
        let points = grid(columns: 3, rows: 3) { column, row in SIMD3<Float>(Float(column) * 0.1, 2.6, -1 - Float(row) * 0.1) }
        let faces = ScanCoverageDepth.faces(points: points, columns: 3, rows: 3, camera: camera)
        XCTAssertFalse(faces.isEmpty)
        XCTAssertTrue(faces.allSatisfy { $0.classification == ScanCoverageGrid.ceilingClass })
    }

    func testDepthJumpAndMissingPointsLeaveNoFace() {
        let jump = grid(columns: 2, rows: 2) { column, row in
            column == 1 && row == 1 ? SIMD3<Float>(0.1, 0, -3) : SIMD3<Float>(Float(column) * 0.1, 0, -1 - Float(row) * 0.1)
        }
        XCTAssertEqual(ScanCoverageDepth.faces(points: jump, columns: 2, rows: 2, camera: camera).count, 0)
        let missing = grid(columns: 2, rows: 2) { column, row in
            column == 0 && row == 0 ? nil : SIMD3<Float>(Float(column) * 0.1, 0, -1 - Float(row) * 0.1)
        }
        XCTAssertEqual(ScanCoverageDepth.faces(points: missing, columns: 2, rows: 2, camera: camera).count, 0)
    }

    func testWrongPointCountGivesNoFaces() {
        XCTAssertTrue(ScanCoverageDepth.faces(points: [nil, nil, nil], columns: 2, rows: 2, camera: camera).isEmpty)
    }

    func testTableTopBetweenFloorAndCameraIsFurniture() {
        XCTAssertEqual(ScanCoverageDepth.classify(center: SIMD3<Float>(0, 0.75, -1), normalY: 1, cameraY: 1.5), ScanCoverageGrid.tableClass)
        XCTAssertEqual(ScanCoverageDepth.classify(center: SIMD3<Float>(0, 0, -1), normalY: 1, cameraY: 1.5), ScanCoverageGrid.floorClass)
        XCTAssertEqual(ScanCoverageDepth.classify(center: SIMD3<Float>(0, 1, -1), normalY: 0.7, cameraY: 1.5), 0)
    }

    func testMeshPillSaysNoLiveMeshOnlyWhenOn() {
        XCTAssertEqual(VuuroLiveMeshPill.label(isOn: true, noMesh: true), "No live mesh")
        XCTAssertEqual(VuuroLiveMeshPill.label(isOn: false, noMesh: true), "Mesh off")
        XCTAssertEqual(VuuroLiveMeshPill.label(isOn: true, noMesh: false), "Mesh on")
    }

    func testTrackingFailureOnAHotPhoneNamesHeat() {
        XCTAssertTrue(CaptureErrorText.isHot(.serious))
        XCTAssertTrue(CaptureErrorText.isHot(.critical))
        XCTAssertFalse(CaptureErrorText.isHot(.fair))
        XCTAssertFalse(CaptureErrorText.isHot(.nominal))
        let error = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "World tracking failure"])
        let hot = CaptureErrorText.message(for: error, partialAvailable: false, isUnitScan: false, thermalState: .serious)
        XCTAssertTrue(hot.contains("too hot"))
        let cool = CaptureErrorText.message(for: error, partialAvailable: false, isUnitScan: false, thermalState: .nominal)
        XCTAssertTrue(cool.contains("lost track of the room"))
        XCTAssertFalse(cool.contains("too hot"))
    }
}
