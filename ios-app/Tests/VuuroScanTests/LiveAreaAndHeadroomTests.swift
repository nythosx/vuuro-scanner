import XCTest
@testable import VuuroScan

final class LiveAreaAndHeadroomTests: XCTestCase {
    private func segments(_ points: [SIMD2<Double>]) -> [(SIMD2<Double>, SIMD2<Double>)] {
        points.indices.map { (points[$0], points[($0 + 1) % points.count]) }
    }

    func testTheLiveAreaFollowsTheWallsOfAnLShapedRoom() throws {
        let walls = segments([
            SIMD2(0, 0), SIMD2(4, 0), SIMD2(4, 2), SIMD2(2, 2), SIMD2(2, 4), SIMD2(0, 4)
        ])
        let area = try XCTUnwrap(CaptureCoordinator.wallLoopArea(walls.shuffled()))
        XCTAssertEqual(area, 12, accuracy: 0.001)
    }

    func testWallsWithSmallGapsStillCloseTheRoom() throws {
        let walls: [(SIMD2<Double>, SIMD2<Double>)] = [
            (SIMD2(0, 0), SIMD2(5, 0.05)),
            (SIMD2(5.1, 0), SIMD2(5, 3)),
            (SIMD2(5, 3.1), SIMD2(0, 3)),
            (SIMD2(0.05, 3), SIMD2(0, 0.1))
        ]
        let area = try XCTUnwrap(CaptureCoordinator.wallLoopArea(walls))
        XCTAssertEqual(area, 15, accuracy: 0.6)
    }

    func testOpenWallsGiveNoLoopArea() {
        let walls: [(SIMD2<Double>, SIMD2<Double>)] = [
            (SIMD2(0, 0), SIMD2(4, 0)),
            (SIMD2(4, 0), SIMD2(4, 3)),
            (SIMD2(4, 3), SIMD2(1, 3))
        ]
        XCTAssertNil(CaptureCoordinator.wallLoopArea(walls))
    }

    func testACrossedLoopGivesNoArea() {
        XCTAssertTrue(CaptureCoordinator.selfCrossing([SIMD2(0, 0), SIMD2(4, 4), SIMD2(4, 0), SIMD2(0, 4)]))
        XCTAssertFalse(CaptureCoordinator.selfCrossing([SIMD2(0, 0), SIMD2(4, 0), SIMD2(4, 4), SIMD2(0, 4)]))
    }

    func testOpenWallsStillGiveAnAreaFromTheirEnds() {
        let walls: [(SIMD2<Double>, SIMD2<Double>)] = [
            (SIMD2(0, 0), SIMD2(4, 0)),
            (SIMD2(4, 0), SIMD2(4, 3)),
            (SIMD2(4, 3), SIMD2(1, 3))
        ]
        XCTAssertEqual(CaptureCoordinator.wallHullArea(walls), 10.5, accuracy: 0.001)
    }

    func testAnLShapedRoomWithGapsAtTheCornersStillGivesItsRealArea() throws {
        let walls: [(SIMD2<Double>, SIMD2<Double>)] = [
            (SIMD2(-1.62, -1.35), SIMD2(2.73, -1.93)),
            (SIMD2(-1.25, 1.44), SIMD2(-1.62, -1.35)),
            (SIMD2(1.29, 1.11), SIMD2(-1.25, 1.44)),
            (SIMD2(2.98, -0.05), SIMD2(1.62, 0.18)),
            (SIMD2(2.73, -1.93), SIMD2(2.98, -0.05)),
            (SIMD2(1.17, 0.62), SIMD2(1.29, 1.11))
        ]
        XCTAssertNil(CaptureCoordinator.wallLoopArea(walls))
        let area = try XCTUnwrap(CaptureCoordinator.wallCornerArea(walls))
        XCTAssertEqual(area, 10.69, accuracy: 0.3)
        XCTAssertLessThan(area, CaptureCoordinator.wallHullArea(walls))
    }

    func testWallsWithAGapAtOneCornerMeetWhereTheirLinesCross() throws {
        let walls: [(SIMD2<Double>, SIMD2<Double>)] = [
            (SIMD2(0, 0), SIMD2(4.6, 0)),
            (SIMD2(5, 0.3), SIMD2(5, 3)),
            (SIMD2(5, 3), SIMD2(0, 3)),
            (SIMD2(0, 3), SIMD2(0, 0))
        ]
        XCTAssertEqual(try XCTUnwrap(CaptureCoordinator.wallCornerArea(walls)), 15, accuracy: 0.01)
    }

    func testOpenWallsGiveNoCornerArea() {
        let walls: [(SIMD2<Double>, SIMD2<Double>)] = [
            (SIMD2(0, 0), SIMD2(4, 0)),
            (SIMD2(4, 0), SIMD2(4, 3)),
            (SIMD2(4, 3), SIMD2(1, 3))
        ]
        XCTAssertNil(CaptureCoordinator.wallCornerArea(walls))
    }

    func testTheLiveAreaUsesTheFloorBoxOnlyWhenNothingElseIsThere() {
        XCTAssertEqual(CaptureCoordinator.liveArea(loop: 10.7, corners: 10.8, floorShape: 11, hull: 11.5, floorBox: 12.7).source, .wallLoop)
        XCTAssertEqual(CaptureCoordinator.liveArea(loop: nil, corners: 10.7, floorShape: 11, hull: 11.5, floorBox: 12.7).source, .wallCorners)
        XCTAssertEqual(CaptureCoordinator.liveArea(loop: nil, corners: nil, floorShape: 11, hull: 11.5, floorBox: 12.7).source, .floorShape)
        let hull = CaptureCoordinator.liveArea(loop: nil, corners: nil, floorShape: 0, hull: 11.5, floorBox: 12.7)
        XCTAssertEqual(hull.source, .wallHull)
        XCTAssertEqual(hull.area, 11.5, accuracy: 0.001)
        XCTAssertEqual(CaptureCoordinator.liveArea(loop: nil, corners: nil, floorShape: 0, hull: 0, floorBox: 12.7).source, .floorBox)
        XCTAssertEqual(CaptureCoordinator.liveArea(loop: nil, corners: nil, floorShape: 0, hull: 0, floorBox: 0).source, CaptureLiveStats.AreaSource.none)
    }

    func testNoWallsGiveNoHullArea() {
        XCTAssertEqual(CaptureCoordinator.wallHullArea([]), 0)
    }

    func testAnExtraWallAfterTheLoopClosesIsIgnored() throws {
        var walls = segments([SIMD2(0, 0), SIMD2(5, 0), SIMD2(5, 3), SIMD2(0, 3)])
        walls.append((SIMD2(0.1, 0.05), SIMD2(0.1, 1.2)))
        let area = try XCTUnwrap(CaptureCoordinator.wallLoopArea(walls))
        XCTAssertEqual(area, 15, accuracy: 0.001)
    }

    func testHeadroomShareCountsTheCellsWithAtLeastOneAndAHalfMetre() throws {
        var cells: Set<CoverageCell> = []
        var ceiling: [CoverageCell: Float] = [:]
        for x in 0..<10 {
            for z in 0..<4 {
                let cell = CoverageCell(x: Int32(x), z: Int32(z))
                cells.insert(cell)
                ceiling[cell] = x < 3 ? 1.1 : 2.6
            }
        }
        let share = try XCTUnwrap(ScanCoverageGrid.headroomShare(cells: cells, ceilingLow: ceiling, floorY: 0))
        XCTAssertEqual(share, 0.7, accuracy: 0.0001)
    }

    func testHeadroomIsUnknownWhenTooMuchFloorHasNoCeilingReading() throws {
        var cells: Set<CoverageCell> = []
        var ceiling: [CoverageCell: Float] = [:]
        for x in 0..<10 {
            for z in 0..<4 {
                let cell = CoverageCell(x: Int32(x), z: Int32(z))
                cells.insert(cell)
                ceiling[cell] = x < 3 ? 1.1 : 2.6
            }
        }
        XCTAssertNotNil(ScanCoverageGrid.headroomShare(cells: cells, ceilingLow: ceiling, floorY: 0, unmeasuredFloorCells: 10))
        XCTAssertNil(ScanCoverageGrid.headroomShare(cells: cells, ceilingLow: ceiling, floorY: 0, unmeasuredFloorCells: 40))
    }

    func testHeadroomNeedsEnoughMeasuredCells() {
        let cell = CoverageCell(x: 0, z: 0)
        XCTAssertNil(ScanCoverageGrid.headroomShare(cells: [cell], ceilingLow: [cell: 2.5], floorY: 0))
    }

    func testTheHeadroomGridListsEachMeasuredCellWithItsHeadroomFlag() throws {
        let low = CoverageCell(x: 2, z: 3)
        let high = CoverageCell(x: 3, z: 3)
        let unmeasured = CoverageCell(x: 4, z: 3)
        let grid = try XCTUnwrap(ScanCoverageGrid.headroomGrid(cells: [high, low, unmeasured], ceilingLow: [low: 1.1, high: 2.6], floorY: 0))
        XCTAssertEqual(grid.cellM, Double(ScanCoverageGrid.cellM), accuracy: 0.0001)
        XCTAssertEqual(grid.cells, [[2, 3, 0], [3, 3, 1]])
        XCTAssertNil(ScanCoverageGrid.headroomGrid(cells: [unmeasured], ceilingLow: [:], floorY: 0))
    }

    func testMergedRoomsCountAnOverlappingCellOnceAndKeepTheLowerHeadroom() throws {
        let first = HeadroomGrid(cellM: 0.25, cells: [[0, 0, 1], [1, 0, 1]])
        let second = HeadroomGrid(cellM: 0.25, cells: [[1, 0, 0], [2, 0, 1]])
        let merged = try XCTUnwrap(HeadroomGrid.merged([first, second], maximumCells: 100))
        XCTAssertEqual(merged.cells, [[0, 0, 1], [1, 0, 0], [2, 0, 1]])
        XCTAssertNil(HeadroomGrid.merged([], maximumCells: 100))
    }

    func testAGridOverTheLimitGetsCoarserInsteadOfLosingCells() {
        var cells: [[Int]] = []
        for x in 0..<20 {
            for z in 0..<10 {
                cells.append([x, z, (x < 4 ? 0 : 1)])
            }
        }
        let limited = HeadroomGrid(cellM: 0.25, cells: cells).limited(to: 60)
        XCTAssertEqual(limited.cellM, 0.5, accuracy: 0.0001)
        XCTAssertEqual(limited.cells.count, 50)
        XCTAssertEqual(limited.cells.filter { $0[2] == 0 }.count, 10)
        XCTAssertEqual(HeadroomGrid(cellM: 0.25, cells: cells).limited(to: 500).cells.count, 200)
    }

    func testTheExportSendsTheHeadroomGrid() throws {
        var export = RoomPlanCaptureExport(story: 0, floors: [], walls: [], doors: [], windows: [], openings: [], objects: [])
        export.headroomGrid = HeadroomGrid(cellM: 0.25, cells: [[1, 2, 1]])
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(export), encoding: .utf8))
        XCTAssertTrue(json.contains("\"headroom_grid_1_5m\":{"))
        XCTAssertTrue(json.contains("\"cell_m\":0.25"))
    }

    func testTheExportSendsTheHeadroomShare() throws {
        var export = RoomPlanCaptureExport(story: 0, floors: [], walls: [], doors: [], windows: [], openings: [], objects: [])
        export.headroomShare = 0.8
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(export), encoding: .utf8))
        XCTAssertTrue(json.contains("\"headroom_1_5m_share\":0.8"))
    }
}
